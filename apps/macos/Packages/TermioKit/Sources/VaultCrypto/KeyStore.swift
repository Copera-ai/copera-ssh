import Foundation
import Security
import Synchronization

/// The MK at rest plus the identity it was verified for (§4.5, §5.1).
public struct StoredAccountKey: Sendable {
    public var userId: ObjectId
    /// The server device whose grant (or recovery self-grant) produced the MK.
    public var deviceId: ObjectId
    public var accountKey: AccountKey

    public init(userId: ObjectId, deviceId: ObjectId, accountKey: AccountKey) {
        self.userId = userId
        self.deviceId = deviceId
        self.accountKey = accountKey
    }
}

/// Persists the device key and the MK (§5.1). Safe to call from any thread.
public protocol KeyStore: Sendable {
    func loadDeviceKey() throws -> DeviceKey?
    func saveDeviceKey(_ key: DeviceKey) throws
    func loadAccountKey() throws -> StoredAccountKey?
    func saveAccountKey(_ key: StoredAccountKey) throws
    /// Sign-out (§5.5): MK and device key.
    func deleteAll() throws
}

public struct KeychainError: Error, Equatable, Sendable {
    public let status: OSStatus
}

/// Keychain generic passwords, `AfterFirstUnlockThisDeviceOnly`, never synchronized. The
/// Secure Enclave device key is stored as its enclave-bound `dataRepresentation`.
///
/// The service name (``VaultCrypto/keychainService``) and account names are protocol
/// constants: they never change with branding, or existing installs lose their keys.
public struct KeychainKeyStore: KeyStore {
    public let service: String
    /// The data-protection keychain honours `kSecAttrAccessible`; it requires the app's
    /// code signature (application identifier). Unsigned test binaries pass `false`.
    public let useDataProtectionKeychain: Bool

    /// Protocol constants.
    static let deviceKeyAccount = "device-key"
    static let accountKeyAccount = "account-key"

    public init(service: String = VaultCrypto.keychainService, useDataProtectionKeychain: Bool = true) {
        self.service = service
        self.useDataProtectionKeychain = useDataProtectionKeychain
    }

    private struct StoredDeviceKey: Codable {
        var kind: DeviceKey.Kind
        var data: Data
    }

    private struct StoredAccount: Codable {
        var userId: ObjectId
        var deviceId: ObjectId
        var key: Data
    }

    public func loadDeviceKey() throws -> DeviceKey? {
        guard let data = try read(Self.deviceKeyAccount) else { return nil }
        let stored = try JSONDecoder().decode(StoredDeviceKey.self, from: data)
        return try DeviceKey(kind: stored.kind, persistentData: stored.data)
    }

    public func saveDeviceKey(_ key: DeviceKey) throws {
        try write(Self.deviceKeyAccount, JSONEncoder().encode(StoredDeviceKey(kind: key.kind, data: key.persistentData)))
    }

    public func loadAccountKey() throws -> StoredAccountKey? {
        guard let data = try read(Self.accountKeyAccount) else { return nil }
        let stored = try JSONDecoder().decode(StoredAccount.self, from: data)
        return try StoredAccountKey(userId: stored.userId, deviceId: stored.deviceId, accountKey: AccountKey(bytes: stored.key))
    }

    public func saveAccountKey(_ key: StoredAccountKey) throws {
        let stored = StoredAccount(userId: key.userId, deviceId: key.deviceId, key: key.accountKey.rawBytes)
        try write(Self.accountKeyAccount, JSONEncoder().encode(stored))
    }

    public func deleteAll() throws {
        try delete(Self.accountKeyAccount)
        try delete(Self.deviceKeyAccount)
    }

    // MARK: Keychain

    private func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: useDataProtectionKeychain,
            kSecAttrSynchronizable as String: false,
        ]
    }

    private func read(_ account: String) throws -> Data? {
        var query = query(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound: return nil
        default: throw KeychainError(status: status)
        }
    }

    private func write(_ account: String, _ data: Data) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(account).merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    private func delete(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

/// Process-local key store for tests and previews.
public final class InMemoryKeyStore: KeyStore {
    private struct State {
        var deviceKey: DeviceKey?
        var accountKey: StoredAccountKey?
    }

    private let state = Mutex(State())

    public init(deviceKey: DeviceKey? = nil, accountKey: StoredAccountKey? = nil) {
        state.withLock { $0 = State(deviceKey: deviceKey, accountKey: accountKey) }
    }

    public func loadDeviceKey() throws -> DeviceKey? { state.withLock { $0.deviceKey } }
    public func saveDeviceKey(_ key: DeviceKey) throws { state.withLock { $0.deviceKey = key } }
    public func loadAccountKey() throws -> StoredAccountKey? { state.withLock { $0.accountKey } }
    public func saveAccountKey(_ key: StoredAccountKey) throws { state.withLock { $0.accountKey = key } }
    public func deleteAll() throws { state.withLock { $0 = State() } }
}
