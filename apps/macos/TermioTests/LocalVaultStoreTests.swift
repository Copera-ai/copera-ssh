import Foundation
import SyncKit
import TermioCore
import Synchronization
import Testing

@Suite struct LocalVaultStoreTests {
    private func makeLocal() throws -> LocalVaultRepository {
        try LocalVaultRepository(directory: nil, keyStore: InMemoryLocalVaultKeyStore())
    }

    @Test func migratesEveryLocalVault() async throws {
        let local = try makeLocal()
        let personal = try #require(await local.vaults().first)
        try await local.save(.host(Host(vaultID: personal.id, address: "192.0.2.60")))
        let team = Vault(id: .random(), name: "Team", kind: .shared)
        try await local.addVault(team)
        let group = HostGroup(vaultID: team.id, name: "Edge")
        try await local.save(.group(group))
        try await local.save(.host(Host(vaultID: team.id, address: "192.0.2.61", parentID: group.id, tags: ["edge"])))

        let account = Vault(id: .random(), name: "Personal", kind: .personal)
        let destination = InMemoryVaultRepository(vaults: [account])
        let result = try await LocalVaultMigration.migrateAll(from: local, to: destination, personal: account.id) { name in
            let created = Vault(id: .random(), name: name, kind: .shared)
            await destination.addVault(created)
            return created.id
        }

        #expect(result == LocalVaultMigration.Result(items: 3, vaults: 1))
        #expect(try await destination.snapshot(of: account.id).hosts.count == 1)
        let shared = try #require(await destination.vaults().first { $0.kind == .shared })
        #expect(shared.name == "Team")
        let copied = try await destination.snapshot(of: shared.id)
        #expect(copied.groups[group.id] != nil)
        #expect(copied.hosts.values.first?.parentID == group.id)
        #expect(copied.tags.contains("edge"))
    }

    @Test func failedVaultCreationKeepsLocalData() async throws {
        let local = try makeLocal()
        try await local.addVault(Vault(id: .random(), name: "Team", kind: .shared))
        let account = Vault(id: .random(), name: "Personal", kind: .personal)
        let destination = InMemoryVaultRepository(vaults: [account])
        await #expect(throws: LocalVaultError.self) {
            try await LocalVaultMigration.migrateAll(from: local, to: destination, personal: account.id) { _ in
                throw LocalVaultError.unreadable
            }
        }
        #expect(await local.vaults().map(\.name) == ["Personal", "Team"])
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
