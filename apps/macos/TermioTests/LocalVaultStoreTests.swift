import Foundation
import SyncKit
import TermioCore
import Synchronization
import Testing

@Suite struct LocalVaultStoreTests {
    private func makeLocal() throws -> LocalVaultRepository {
        try LocalVaultRepository(directory: nil, keyStore: InMemoryLocalVaultKeyStore())
    }

    @Test func detectsContentInAnyVault() async throws {
        let local = try makeLocal()
        #expect(await !LocalVaultMigration.hasContent(local))
        let team = Vault(id: .random(), name: "Team", kind: .shared)
        try await local.addVault(team)
        #expect(await LocalVaultMigration.hasContent(local))
        try await local.deleteVault(team.id)
        #expect(await !LocalVaultMigration.hasContent(local))
        let personal = try #require(await local.vaults().first)
        try await local.save(.key(KeyItem(vaultID: personal.id, label: "deploy", keyType: "ed25519")))
        #expect(await LocalVaultMigration.hasContent(local))
    }

    @Test func fallsBackToAnEmptyStoreWithoutDeletingAnything() async {
        let deleted = Counter()
        let failing = LocalStoreFactory(open: { throw LocalVaultError.keyMismatch }, deleteStore: { deleted.increment() })
        let opened = failing.openOrFallback()
        #expect(opened.error == .keyMismatch)
        #expect(await opened.store.vaults().map(\.kind) == [.personal])
        #expect(deleted.value == 0)

        let keychain = LocalStoreFactory(open: { throw CocoaError(.fileReadUnknown) }, deleteStore: {})
        #expect(keychain.openOrFallback().error == .unreadable)
        #expect(LocalStoreFactory.inMemory().openOrFallback().error == nil)
    }

    @Test func wipeEmptiesTheStore() async throws {
        let local = try makeLocal()
        try await local.addVault(Vault(id: .random(), name: "Team", kind: .shared))
        try await local.wipe()
        #expect(await local.vaults().isEmpty)
    }
}

private final class Counter: Sendable {
    private let storage = Mutex(0)
    var value: Int { storage.withLock { $0 } }
    func increment() { storage.withLock { $0 += 1 } }
}
