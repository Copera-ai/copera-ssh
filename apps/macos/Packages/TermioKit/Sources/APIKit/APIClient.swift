import Foundation

/// Typed client for the Copera SSH sync API (`docs/api.md`).
///
/// Adds `Authorization: Bearer` from the ``TokenStore``, refreshing first when the access token
/// is about to expire, and once more on a `401` (single-flight across concurrent tasks, see
/// ``TokenRefresher``) before retrying once. `429` / `503` are surfaced with
/// ``APIError/retryAfter``; scheduling a retry is the caller's job. Never logs tokens, proofs
/// or blobs.
public final class APIClient: TermioAPI {
    public let configuration: APIConfiguration
    public let tokenStore: any TokenStore
    public let session: URLSession
    let oauth: CoperaOAuthHTTP
    let refresher: TokenRefresher
    let timing: SyncEventsTiming
    let now: @Sendable () -> Date

    /// - Parameter onSignedOut: called when Copera rejects the refresh token (the grant is
    ///   dead) and the stored tokens were cleared. Keys and caches are the caller's business.
    public convenience init(
        configuration: APIConfiguration,
        tokenStore: any TokenStore,
        session: URLSession = .shared,
        onSignedOut: (@Sendable () -> Void)? = nil
    ) {
        self.init(
            configuration: configuration, tokenStore: tokenStore, session: session, onSignedOut: onSignedOut,
            timing: SyncEventsTiming(), now: { Date() }
        )
    }

    /// Test seam: injectable SSE timings and clock.
    init(
        configuration: APIConfiguration,
        tokenStore: any TokenStore,
        session: URLSession,
        onSignedOut: (@Sendable () -> Void)?,
        timing: SyncEventsTiming,
        now: @escaping @Sendable () -> Date
    ) {
        self.configuration = configuration
        self.tokenStore = tokenStore
        self.session = session
        self.timing = timing
        self.now = now
        oauth = CoperaOAuthHTTP(configuration: configuration, session: session, now: now)
        refresher = TokenRefresher(tokenStore: tokenStore, oauth: oauth, onSignedOut: onSignedOut, now: now)
    }

    public var isSignedIn: Bool { storedTokens() != nil }

    public func storedTokens() -> AuthTokens? {
        try? tokenStore.load()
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

        let tokens = try await refresher.validTokens()
        urlRequest.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
        do {
            return try await execute(urlRequest)
        } catch let error as APIError where error.status == 401 {
            let refreshed = try await refresher.refresh(after: tokens.accessToken)
            urlRequest.setValue("Bearer \(refreshed.accessToken)", forHTTPHeaderField: "Authorization")
            return try await execute(urlRequest)
        }
    }

    private func execute(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        let watch = RequestGuard()
        do {
            (data, response) = try await session.data(for: request, delegate: watch)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw watch.neverReached(error)
                ? APIClientError.unreachable(error.localizedDescription) : APIClientError.transport(error.localizedDescription)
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
        // `path` segments are already percent-escaped (`segment`): append them as is, or `%`
        // would be escaped a second time.
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        components.percentEncodedPath += "/" + path
        if !query.isEmpty {
            // Strict escaping: `+` in a search must not read as a space on the server.
            components.percentEncodedQueryItems = query.map { URLQueryItem(name: $0.name, value: $0.value.map(FormEncoding.escape)) }
        }
        var request = URLRequest(url: components.url ?? baseURL)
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
