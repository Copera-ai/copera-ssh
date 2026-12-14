import CryptoKit
import Foundation
import Security

/// Copera OAuth 2.1 for the first-party `copera-ssh` public client (`docs/api.md`, "Sign in"):
/// authorization code + PKCE S256, loopback redirect, opaque rotating tokens.
public enum CoperaOAuth {
    /// First-party client registered by Copera.
    public static let clientId = "copera-ssh"
    /// Scope that admits the token on the `/public/v1/ssh` routes.
    public static let scope = "access_ssh"
    /// Path of the browser callback on the loopback origin.
    public static let callbackPath = "/oauth/callback"
    /// How long one sign-in waits for the browser.
    public static let attemptTimeout: Duration = .seconds(600)
    /// Deadline of one token, refresh or revoke request.
    static let requestTimeout: TimeInterval = 30

    /// A PKCE verifier (32 random bytes, base64url) and its S256 challenge.
    struct PKCE: Sendable {
        let verifier: String
        let challenge: String

        static func make() -> PKCE {
            let verifier = randomToken()
            return PKCE(verifier: verifier, challenge: challenge(for: verifier))
        }

        static func challenge(for verifier: String) -> String {
            Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncodedString()
        }
    }

    /// `bytes` random bytes as base64url (CSRF state, PKCE verifier).
    static func randomToken(bytes: Int = 32) -> String {
        var data = Data(count: bytes)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return data.base64URLEncodedString()
    }

    /// `GET <origin>/oauth/authorize?...` for one attempt; `nil` when not configured.
    static func authorizeURL(
        configuration: APIConfiguration, redirectURI: String, state: String, challenge: String
    ) -> URL? {
        guard var components = configuration.oauthURL("authorize").flatMap({
            URLComponents(url: $0, resolvingAgainstBaseURL: false)
        }), let resource = configuration.oauthResource else { return nil }
        components.percentEncodedQueryItems = [
            ("response_type", "code"),
            ("client_id", clientId),
            ("redirect_uri", redirectURI),
            ("state", state),
            ("code_challenge", challenge),
            ("code_challenge_method", "S256"),
            ("resource", resource),
            ("scope", scope),
        ].map { URLQueryItem(name: $0, value: FormEncoding.escape($1)) }
        return components.url
    }
}

/// The profile Copera sends with a token response (display only; ids come from `GET /session`).
public struct CoperaAccount: Sendable, Equatable {
    public var name: String
    public var email: String
    public var workspaceName: String

    public init(name: String, email: String, workspaceName: String) {
        self.name = name
        self.email = email
        self.workspaceName = workspaceName
    }
}

/// The result of a code exchange or a refresh.
struct CoperaGrant: Sendable, Equatable {
    var tokens: AuthTokens
    var account: CoperaAccount?
}

/// Sign-in and token failures. Associated values never carry a token or a response body.
public enum CoperaOAuthError: Error, Equatable, Sendable {
    /// The refresh token was rejected (HTTP 4xx but 408/429): this grant is dead, sign in again.
    case grantRevoked
    /// The browser came back with an OAuth `error` (e.g. `access_denied`).
    case denied(String)
    /// Nobody completed the sign-in in the browser within ``CoperaOAuth/attemptTimeout``.
    case timedOut
    /// The authorize URL could not be opened.
    case browserUnavailable
    /// The loopback listener could not start.
    case listenerFailed(String)
    /// A token endpoint answered with a non-2xx status.
    case http(operation: String, status: Int)
    /// A token endpoint answered with fields this app does not understand.
    case invalidResponse(operation: String)
    /// No HTTP answer (offline, timeout, refused redirect).
    case transport(operation: String)
}

/// `POST <origin>/oauth/{token,revoke}` (form bodies, redirects refused).
struct CoperaOAuthHTTP: Sendable {
    let configuration: APIConfiguration
    let session: URLSession
    var now: @Sendable () -> Date = { Date() }

    func exchange(code: String, verifier: String, redirectURI: String) async throws -> CoperaGrant {
        guard let resource = configuration.oauthResource else { throw APIClientError.notConfigured }
        let (status, data) = try await post("exchange", "token", [
            ("grant_type", "authorization_code"), ("code", code), ("redirect_uri", redirectURI),
            ("code_verifier", verifier), ("client_id", CoperaOAuth.clientId), ("resource", resource),
        ])
        guard (200..<300).contains(status) else { throw CoperaOAuthError.http(operation: "exchange", status: status) }
        return try parseGrant("exchange", data)
    }

    /// Copera rotates refresh tokens: persist the result before anything else uses it.
    func refresh(refreshToken: String) async throws -> CoperaGrant {
        let (status, data) = try await post("refresh", "token", [
            ("grant_type", "refresh_token"), ("refresh_token", refreshToken), ("client_id", CoperaOAuth.clientId),
        ])
        // Copera's token endpoint does not use RFC 6749 error bodies; the status alone decides.
        // Any 4xx ends the sign-in, except the transient 408 and 429 (retry later, pair kept).
        if (400..<500).contains(status), status != 408, status != 429 { throw CoperaOAuthError.grantRevoked }
        guard (200..<300).contains(status) else { throw CoperaOAuthError.http(operation: "refresh", status: status) }
        return try parseGrant("refresh", data)
    }

    func revoke(token: String) async throws {
        let (status, _) = try await post("revoke", "revoke", [("token", token)])
        guard (200..<300).contains(status) else { throw CoperaOAuthError.http(operation: "revoke", status: status) }
    }

    private func post(_ operation: String, _ path: String, _ form: [(String, String)]) async throws -> (Int, Data) {
        guard let url = configuration.oauthURL(path) else { throw APIClientError.notConfigured }
        var request = URLRequest(url: url, timeoutInterval: CoperaOAuth.requestTimeout)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(FormEncoding.encode(form).utf8)
        do {
            // Credentials in the body must never follow a redirect to another endpoint.
            let (data, response) = try await session.data(for: request, delegate: RefuseRedirects.shared)
            guard let http = response as? HTTPURLResponse else { throw CoperaOAuthError.transport(operation: operation) }
            return (http.statusCode, data)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is URLError {
            throw CoperaOAuthError.transport(operation: operation)
        }
    }

    private struct TokenResponse: Decodable {
        struct Account: Decodable {
            var name: String
            var email: String
            var workspaceName: String

            enum CodingKeys: String, CodingKey { case name, email, workspaceName = "workspace_name" }
        }

        var accessToken: String
        var refreshToken: String
        var expiresIn: Double
        var tokenType: String
        var account: Account?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token", refreshToken = "refresh_token", expiresIn = "expires_in"
            case tokenType = "token_type", account
        }
    }

    private func parseGrant(_ operation: String, _ data: Data) throws -> CoperaGrant {
        guard let body = try? JSONDecoder().decode(TokenResponse.self, from: data),
              !body.accessToken.isEmpty, !body.refreshToken.isEmpty, body.expiresIn > 0,
              body.tokenType.lowercased() == "bearer"
        else { throw CoperaOAuthError.invalidResponse(operation: operation) }
        return CoperaGrant(
            tokens: AuthTokens(
                accessToken: body.accessToken, refreshToken: body.refreshToken,
                expiresAt: now().addingTimeInterval(body.expiresIn)
            ),
            account: body.account.map { CoperaAccount(name: $0.name, email: $0.email, workspaceName: $0.workspaceName) }
        )
    }
}

/// Fails any redirect (the request then ends with the 3xx response).
private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = RefuseRedirects()

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}

/// `application/x-www-form-urlencoded` with everything but RFC 3986 unreserved characters escaped.
enum FormEncoding {
    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    static func encode(_ pairs: [(String, String)]) -> String {
        pairs.map { "\(escape($0))=\(escape($1))" }.joined(separator: "&")
    }
}
