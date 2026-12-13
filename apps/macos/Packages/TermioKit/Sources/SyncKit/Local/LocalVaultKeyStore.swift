import Foundation
import Security
import Synchronization
import VaultCrypto

/// Holds the random 256-bit key that encrypts the local-only vaults at rest.
public protocol LocalVaultKeyStore: Sendable {
    func loadKey() throws -> Data?
    func saveKey(_ key: Data) throws
    func deleteKey() throws
}

/// Keychain generic password with the same attributes as `KeychainKeyStore` (service
/// ``VaultCrypto/keychainService``, `AfterFirstUnlockThisDeviceOnly`, never synchronized).
/// The account name is a protocol constant: renaming it orphans existing local vaults.
public struct KeychainLocalVaultKeyStore: LocalVaultKeyStore {
    /// Protocol constant.
    public static let baseAccount = "local-vault-key"

    public let service: String
    public let account: String
    public let useDataProtectionKeychain: Bool

    /// - Parameter profile: one key per app profile (nil = the default profile).
    public init(profile: String? = nil, service: String = VaultCrypto.keychainService, useDataProtectionKeychain: Bool = true) {
        self.service = service
        account = profile.map { "\(Self.baseAccount).\($0)" } ?? Self.baseAccount
        self.useDataProtectionKeychain = useDataProtectionKeychain
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: useDataProtectionKeychain,
            kSecAttrSynchronizable as String: false,
        ]
    }

    public func loadKey() throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound: return nil
        default: throw LocalKeychainError(status: status)
        }
    }

    public func saveKey(_ key: Data) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: key,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw LocalKeychainError(status: status) }
    }

    public func deleteKey() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw LocalKeychainError(status: status) }
    }
}

/// A keychain call failed (`OSStatus`).
public struct LocalKeychainError: Error, Equatable, Sendable {
    public let status: OSStatus
}

/// Process-local key store for tests and previews.
public final class InMemoryLocalVaultKeyStore: LocalVaultKeyStore {
    private let key: Mutex<Data?>

    public init(key: Data? = nil) { self.key = Mutex(key) }

    public func loadKey() throws -> Data? { key.withLock { $0 } }
    public func saveKey(_ key: Data) throws { self.key.withLock { $0 = key } }
    public func deleteKey() throws { key.withLock { $0 = nil } }
}
