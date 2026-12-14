import APIKit
import Foundation
import Security
import SyncKit
import VaultCrypto

/// Where this app instance keeps its account: keychain services, sync cache, debug channel.
///
/// Release builds always use the default profile. DEBUG builds launched with
/// `-TermioDebugProfile <name>` get their own keychain items, cache directory and debug
/// notification name, so a second instance on the same Mac acts as another device (or another
/// user) without touching the first one's data.
struct AppProfile: Sendable {
    /// nil = the default profile.
    let name: String?

    static let current: AppProfile = {
        #if DEBUG
        if let name = UserDefaults.standard.string(forKey: "TermioDebugProfile")?.trimmingCharacters(in: .whitespaces),
           !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber }) {
            return AppProfile(name: name)
        }
        #endif
        return AppProfile(name: nil)
    }()

    private var suffix: String { name.map { ".profile-\($0)" } ?? "" }

    var tokenStore: KeychainTokenStore {
        KeychainTokenStore(service: KeychainTokenStore.defaultService + suffix, useDataProtectionKeychain: Self.hasDataProtectionKeychain)
    }

    var keyStore: KeychainKeyStore {
        KeychainKeyStore(service: VaultCrypto.keychainService + suffix, useDataProtectionKeychain: Self.hasDataProtectionKeychain)
    }

    /// The keychain item holding the key of this profile's "Local only" vaults.
    var localVaultKeyStore: KeychainLocalVaultKeyStore {
        KeychainLocalVaultKeyStore(profile: name, useDataProtectionKeychain: Self.hasDataProtectionKeychain)
    }

    /// "Local only" vaults on disk, next to this profile's sync cache.
    var localStore: LocalStoreFactory {
        let directory = cacheDirectory
        let keyStore = localVaultKeyStore
        return LocalStoreFactory(
            open: { try LocalVaultRepository(directory: directory, keyStore: keyStore) },
            deleteStore: { try LocalVaultRepository.deleteStore(directory: directory, keyStore: keyStore) }
        )
    }

    /// The data-protection keychain needs an application identifier, which only a build signed
    /// with a provisioning profile carries (errSecMissingEntitlement otherwise). Without one the
    /// items go to the login keychain, protected by the app's code-signing ACL.
    static let hasDataProtectionKeychain: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil) != nil
    }()

    var cacheDirectory: URL {
        let base = SyncCache.defaultDirectory()
        return name.map { base.appending(path: "profile-\($0)", directoryHint: .isDirectory) } ?? base
    }

    /// Distributed notification name of the DEBUG automation channel.
    var debugNotificationName: String {
        (Bundle.main.bundleIdentifier ?? "app") + ".debug" + (name.map { ".\($0)" } ?? "")
    }

    /// Device name sent to `POST /devices` (a second profile on the same Mac gets its own name).
    var deviceName: String {
        let base = APIBindDeviceRequest.defaultDeviceName()
        return name.map { "\(base) (\($0))" } ?? base
    }
}
