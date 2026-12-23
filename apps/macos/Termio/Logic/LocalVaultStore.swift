import Foundation
import SyncKit
import TermioCore

/// What "Local only" mode needs from its repository beyond `VaultRepository`: managing its own
/// vaults, and wiping everything once "Sign in to sync" moved it into the account.
protocol LocalVaults: VaultRepository {
    func addVault(_ vault: Vault) async throws
    func renameVault(_ vault: VaultID, to name: String) async throws
    func deleteVault(_ vault: VaultID) async throws
    func wipe() async throws
    /// Another value every time an item changes; the same one after a relaunch.
    func itemVersions(in vault: VaultID) async throws -> [ItemID: String]
}

extension LocalVaultRepository: LocalVaults {}

/// Opens the "Local only" store, again after a wipe or "Start over".
struct LocalStoreFactory: Sendable {
    /// Opens (or creates) the store. Throws ``LocalVaultError`` when it exists but cannot be opened.
    var open: @Sendable () throws -> any LocalVaults
    /// "Start over": deletes the store and its key without opening them.
    var deleteStore: @Sendable () throws -> Void
    /// DEBUG: invented demo data is seeded into the store opened at launch.
    var seedsDemoData = false

    /// The store, or an empty in-memory one plus the reason the real one could not be opened.
    /// Nothing is deleted on failure.
    func openOrFallback() -> (store: any LocalVaults, error: LocalVaultError?) {
        do {
            return (try open(), nil)
        } catch {
            return (Self.emptyInMemoryStore(), error as? LocalVaultError ?? .unreadable)
        }
    }

    /// A store that lives in memory only (tests, DEBUG demo data, and the fallback above).
    static func inMemory(seedsDemoData: Bool = false) -> LocalStoreFactory {
        LocalStoreFactory(open: { emptyInMemoryStore() }, deleteStore: {}, seedsDemoData: seedsDemoData)
    }

    /// An in-memory SQLite database with an in-memory key cannot fail to open.
    static func emptyInMemoryStore() -> any LocalVaults {
        // swiftlint:disable:next force_try
        try! LocalVaultRepository(directory: nil, keyStore: InMemoryLocalVaultKeyStore())
    }
}
