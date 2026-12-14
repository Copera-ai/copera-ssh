import Foundation

/// URLSession client for the Copera SSH sync API (`docs/api.md`): Sign in with Copera
/// (OAuth code + PKCE, loopback redirect), token store, single-flight refresh, typed DTOs and
/// the `/events` SSE stream.
public enum APIKit {
    public static let moduleName = "APIKit"
}

/// Where Copera lives. Everything is derived from one origin: OAuth under `/oauth/*`, the sync
/// API under `/public/v1/ssh`, the OAuth resource `<origin>/ssh`.
public struct APIConfiguration: Sendable, Equatable {
    /// Info.plist key holding the Copera API origin, e.g. `https://api.copera.ai`.
    public static let infoPlistKey = "TermioAPIBaseURL"
    /// Environment override of the origin (local Copera, e.g. `http://127.0.0.1:8081`).
    public static let environmentKey = "TERMIO_API_BASE_URL"

    /// Normalized origin (scheme, host, port; no path). `nil` = not configured (every call
    /// throws ``APIClientError/notConfigured``).
    public let origin: URL?

    /// `origin` must pass ``validatedOrigin(_:)``; anything else leaves the client unconfigured.
    public init(origin: URL?) {
        self.origin = origin.flatMap(Self.validatedOrigin)
    }

    /// Base URL of the sync API routes.
    public var baseURL: URL? { origin?.appending(path: "public/v1/ssh") }
    /// The OAuth resource indicator the tokens are bound to.
    public var oauthResource: String? { origin.map { $0.absoluteString + "/ssh" } }

    func oauthURL(_ path: String) -> URL? { origin?.appending(path: "oauth/\(path)") }

    /// Reads the environment override, then ``infoPlistKey``; empty or invalid gives `nil`.
    public static func fromBundle(
        _ bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> APIConfiguration {
        let plist = bundle.object(forInfoDictionaryKey: infoPlistKey) as? String
        let raw = [environment[environmentKey], plist]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return APIConfiguration(origin: raw.flatMap(URL.init(string:)))
    }

    /// HTTPS, or plain HTTP to a loopback address only; no credentials, query or fragment;
    /// path empty or `/`. Returns `scheme://host[:port]`.
    public static func validatedOrigin(_ url: URL) -> URL? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/"
        else { return nil }
        let loopback = ["127.0.0.1", "::1", "localhost"].contains(host)
        guard scheme == "https" || (scheme == "http" && loopback) else { return nil }
        var origin = URLComponents()
        origin.scheme = scheme
        origin.host = host
        origin.port = components.port
        return origin.url
    }
}

extension Data {
    /// Canonical base64url without padding (`docs/api.md`, "Binary").
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
