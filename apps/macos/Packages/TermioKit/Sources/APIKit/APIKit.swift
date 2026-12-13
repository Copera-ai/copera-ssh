import Foundation

/// URLSession client for the Termio API (`docs/api.md`): token store,
/// single-flight refresh, typed DTOs and the `/sync/events` SSE stream.
public enum APIKit {
    public static let moduleName = "APIKit"
}

/// Where the API lives. The app sets ``infoPlistKey`` in its Info.plist.
public struct APIConfiguration: Sendable {
    /// Info.plist key holding the API base URL, e.g. `https://host/api`.
    public static let infoPlistKey = "TermioAPIBaseURL"

    /// Base URL ending with `/api`; `nil` = not configured (every call throws
    /// ``APIClientError/notConfigured``).
    public var baseURL: URL?

    public init(baseURL: URL?) {
        self.baseURL = baseURL
    }

    /// Reads ``infoPlistKey`` from `bundle`; an empty or missing value gives `nil`.
    public static func fromBundle(_ bundle: Bundle = .main) -> APIConfiguration {
        let raw = (bundle.object(forInfoDictionaryKey: infoPlistKey) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty, let url = URL(string: raw), url.scheme != nil else {
            return APIConfiguration(baseURL: nil)
        }
        return APIConfiguration(baseURL: url)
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
