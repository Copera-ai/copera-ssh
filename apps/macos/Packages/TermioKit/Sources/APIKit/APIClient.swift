import Foundation

/// Typed client for the Termio HTTP API (`docs/api.md`).
///
/// Adds `Authorization: Bearer` from the ``TokenStore``. On a `401` it
/// refreshes the session once (single-flight across concurrent tasks) and
/// retries once. `429` / `503` are surfaced with ``APIError/retryAfter``;
/// scheduling a retry is the caller's job. Never logs tokens, proofs or blobs.
public final class APIClient: TermioAPI {
    public let configuration: APIConfiguration
    public let tokenStore: any TokenStore
    public let session: URLSession
    let refresher: TokenRefresher
    let timing: SyncEventsTiming

    /// - Parameter onSignedOut: called when the refresh token is rejected and
    ///   the stored tokens were cleared.
    public convenience init(
        configuration: APIConfiguration,
        tokenStore: any TokenStore,
        session: URLSession = .shared,
        onSignedOut: (@Sendable () -> Void)? = nil
    ) {
        self.init(
            configuration: configuration,
            tokenStore: tokenStore,
            session: session,
            onSignedOut: onSignedOut,
            timing: SyncEventsTiming(),
            refreshRaceDelay: .milliseconds(200)
        )
    }

    /// Test seam: injectable SSE timings and `REFRESH_RACE` re-read delay.
    init(
        configuration: APIConfiguration,
        tokenStore: any TokenStore,
        session: URLSession,
        onSignedOut: (@Sendable () -> Void)?,
        timing: SyncEventsTiming,
        refreshRaceDelay: Duration
    ) {
        self.configuration = configuration
        self.tokenStore = tokenStore
        self.session = session
        self.timing = timing
        self.refresher = TokenRefresher(tokenStore: tokenStore, onSignedOut: onSignedOut, raceDelay: refreshRaceDelay)
    }

    public var isSignedIn: Bool { storedTokens() != nil }

    public func storedTokens() -> AuthTokens? {
        try? tokenStore.load()
    }

    // MARK: Auth

    public func register(_ request: APIRegisterRequest) async throws -> APIAuthSession {
        let response: APIAuthSession = try await send(.json("POST", "auth/register", body: request), auth: false)
        try tokenStore.save(response.tokens)
        return response
    }

    public func login(_ request: APILoginRequest) async throws -> APIAuthSession {
        let response: APIAuthSession = try await send(.json("POST", "auth/login", body: request), auth: false)
        try tokenStore.save(response.tokens)
        return response
    }

    /// Signs this device out server-side (best effort), then clears the tokens.
    public func logout() async throws {
        if storedTokens() != nil {
            try? await sendEmpty(Request(method: "POST", path: "auth/logout"))
        }
        try tokenStore.clear()
    }

    public func changePassword(current: String, new: String) async throws {
        struct Body: Encodable { var currentPassword: String; var newPassword: String }
        try await sendEmpty(.json("PUT", "auth/password", body: Body(currentPassword: current, newPassword: new)))
    }

    // MARK: Transport

    func send<T: Decodable>(_ request: Request, auth: Bool = true) async throws -> T {
        let data = try await perform(request, auth: auth)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw APIClientError.invalidResponse("\(request.method) \(request.path): \(error)")
        }
    }

    func sendEmpty(_ request: Request, auth: Bool = true) async throws {
        _ = try await perform(request, auth: auth)
    }

    private func perform(_ request: Request, auth: Bool) async throws -> Data {
        guard let baseURL = configuration.baseURL else { throw APIClientError.notConfigured }
        var urlRequest = request.urlRequest(baseURL: baseURL)
        guard auth else { return try await execute(urlRequest) }

        guard let tokens = try tokenStore.load() else { throw APIClientError.notSignedIn }
        urlRequest.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
        do {
            return try await execute(urlRequest)
        } catch let error as APIError where error.status == 401 {
            let refreshed = try await refresher.refresh(after: tokens.accessToken, client: self)
            urlRequest.setValue("Bearer \(refreshed.accessToken)", forHTTPHeaderField: "Authorization")
            return try await execute(urlRequest)
        }
    }

    private func execute(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw APIClientError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw APIClientError.invalidResponse("non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.from(
                status: http.statusCode,
                body: data,
                retryAfterHeader: http.value(forHTTPHeaderField: "Retry-After")
            )
        }
        return data
    }

    /// `POST /auth/refresh` without touching the store.
    func postRefresh(refreshToken: String) async throws -> AuthTokens {
        struct Body: Encodable { var refreshToken: String }
        let response: APIAuthSession = try await send(
            .json("POST", "auth/refresh", body: Body(refreshToken: refreshToken)),
            auth: false
        )
        return response.tokens
    }
}

/// A relative API request.
struct Request: Sendable {
    var method: String
    var path: String
    var query: [URLQueryItem] = []
    var body: Data?
    var headers: [String: String] = [:]

    /// Adds `X-Key-Proof: b64url(ownerProof)` (✱ routes only).
    func proving(_ proof: Data) -> Request {
        var copy = self
        copy.headers["X-Key-Proof"] = proof.base64URLEncodedString()
        return copy
    }

    static func get(_ path: String, query: [URLQueryItem] = []) -> Request {
        Request(method: "GET", path: path, query: query)
    }

    static func json(_ method: String, _ path: String, body: some Encodable) -> Request {
        // Encoding plain DTOs cannot fail.
        Request(method: method, path: path, body: try? JSONEncoder().encode(body))
    }

    func urlRequest(baseURL: URL) -> URLRequest {
        var url = baseURL.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }
}

/// Single-flight token refresh shared by every request and the SSE stream.
actor TokenRefresher {
    private let tokenStore: any TokenStore
    private let onSignedOut: (@Sendable () -> Void)?
    private let raceDelay: Duration
    private var inFlight: Task<AuthTokens, any Error>?

    /// How many times a `REFRESH_RACE` re-reads the store before giving up.
    static let raceRereads = 3

    init(tokenStore: any TokenStore, onSignedOut: (@Sendable () -> Void)?, raceDelay: Duration) {
        self.tokenStore = tokenStore
        self.onSignedOut = onSignedOut
        self.raceDelay = raceDelay
    }

    /// Returns tokens newer than `staleAccessToken`, refreshing if nobody has yet.
    func refresh(after staleAccessToken: String?, client: APIClient) async throws -> AuthTokens {
        if let inFlight { return try await inFlight.value }
        let task = Task { [tokenStore, onSignedOut, raceDelay] in
            guard let current = try tokenStore.load() else { throw APIClientError.notSignedIn }
            // An earlier refresh already rotated the tokens.
            if let staleAccessToken, current.accessToken != staleAccessToken { return current }
            do {
                let fresh = try await client.postRefresh(refreshToken: current.refreshToken)
                try tokenStore.save(fresh)
                return fresh
            } catch let error as APIError where error.code == .refreshRace {
                // A concurrent caller rotated this refresh token: use what it stored.
                for attempt in 0...Self.raceRereads {
                    if attempt > 0 { try await Task.sleep(for: raceDelay) }
                    if let newer = try tokenStore.load(), newer.refreshToken != current.refreshToken { return newer }
                }
                throw error
            } catch let error as APIError where error.status == 401 || error.status == 403 {
                try? tokenStore.clear()
                onSignedOut?()
                throw APIClientError.notSignedIn
            }
        }
        inFlight = task
        defer { inFlight = nil }
        return try await task.value
    }
}
