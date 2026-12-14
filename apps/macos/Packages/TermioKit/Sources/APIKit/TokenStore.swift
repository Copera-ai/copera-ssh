import Foundation
import Security
import Synchronization

/// One Copera OAuth grant: a 1 h access token and a rotating refresh token. Never log any field
/// but ``expiresAt``.
public struct AuthTokens: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String
    /// When the access token stops working (server `expires_in` from the response time).
    public var expiresAt: Date

    public init(accessToken: String, refreshToken: String, expiresAt: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }
}

/// Persists the grant. Implementations must be safe from any thread; `save` must be durable
/// when it returns (the refresher relies on it before using a rotated token).
public protocol TokenStore: Sendable {
    func load() throws -> AuthTokens?
    func save(_ tokens: AuthTokens) throws
    func clear() throws
}

/// One generic-password keychain item holding ``AuthTokens`` as JSON.
/// `AfterFirstUnlockThisDeviceOnly`, never synchronized.
public struct KeychainTokenStore: TokenStore {
    public struct Error: Swift.Error, Equatable, CustomStringConvertible {
        public var status: OSStatus
        public var description: String {
            "Keychain error \(status): \(SecCopyErrorMessageString(status, nil) as String? ?? "unknown")"
        }
    }

    /// Protocol constant: changing it signs every existing install out.
    public static let defaultService = "ai.copera.ssh.auth"
    /// Protocol constant: the single item's account name.
    public static let defaultAccount = "tokens"

    public let service: String
    public let account: String
    /// The data-protection keychain honours `kSecAttrAccessible`; it requires the
    /// app's code signature (application identifier). Unsigned test binaries pass `false`.
    public let useDataProtectionKeychain: Bool

    public init(
        service: String = KeychainTokenStore.defaultService,
        account: String = KeychainTokenStore.defaultAccount,
        useDataProtectionKeychain: Bool = true
    ) {
        self.service = service
        self.account = account
        self.useDataProtectionKeychain = useDataProtectionKeychain
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: useDataProtectionKeychain,
            kSecAttrSynchronizable as String: false,
        ]
    }

    public func load() throws -> AuthTokens? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { return nil }
            return try JSONDecoder().decode(AuthTokens.self, from: data)
        case errSecItemNotFound:
            return nil
        default:
            throw Error(status: status)
        }
    }

    public func save(_ tokens: AuthTokens) throws {
        let data = try JSONEncoder().encode(tokens)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let query = baseQuery.merging(attributes) { _, new in new }
            status = SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Error(status: status) }
    }

    public func clear() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Error(status: status) }
    }
}

/// Process-local token store for tests and previews.
public final class InMemoryTokenStore: TokenStore {
    private let tokens: Mutex<AuthTokens?>

    public init(_ tokens: AuthTokens? = nil) {
        self.tokens = Mutex(tokens)
    }

    public func load() throws -> AuthTokens? { tokens.withLock { $0 } }
    public func save(_ tokens: AuthTokens) throws { self.tokens.withLock { $0 = tokens } }
    public func clear() throws { tokens.withLock { $0 = nil } }
}
