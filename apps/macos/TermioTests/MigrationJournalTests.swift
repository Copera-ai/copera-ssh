import Foundation
import Synchronization
import SyncKit
import TermioCore
import Testing

private final class MemoryJournalStore: MigrationJournalStore {
    private let journal = Mutex(MigrationJournal())
    func load() -> MigrationJournal { journal.withLock { $0 } }
    func save(_ journal: MigrationJournal) { self.journal.withLock { $0 = journal } }
    func clear() { journal.withLock { $0 = MigrationJournal() } }
}

private struct Injected: Error {}

/// Forwards to an in-memory repository, failing the `failAt`-th save once.
private actor FlakyRepository: VaultRepository {
    let inner: InMemoryVaultRepository
    private var saves = 0
    private var failAt: Int?
    private(set) var writes = 0

    init(_ inner: InMemoryVaultRepository, failAt: Int?) {
        self.inner = inner
        self.failAt = failAt
    }

    func vaults() async -> [Vault] { await inner.vaults() }
    func snapshot(of vault: VaultID) async throws -> VaultSnapshot { try await inner.snapshot(of: vault) }
    func save(_ item: VaultItem) async throws {
        saves += 1
        if saves == failAt { failAt = nil; throw Injected() }
        writes += 1
        try await inner.save(item)
    }

    func remove(_ ids: [ItemID], in vault: VaultID) async throws { try await inner.remove(ids, in: vault) }
    func transfer(_ request: TransferRequest) async throws -> [ItemID: ItemID] { try await inner.transfer(request) }
    func addTag(_ tag: String, in vault: VaultID) async throws { try await inner.addTag(tag, in: vault) }
    func renameTag(_ tag: String, to newName: String, in vault: VaultID) async throws {
        try await inner.renameTag(tag, to: newName, in: vault)
    }

    func deleteTag(_ tag: String, in vault: VaultID) async throws { try await inner.deleteTag(tag, in: vault) }
    func changes() async -> AsyncStream<VaultChange> { await inner.changes() }
}

@Suite struct MigrationJournalTests {
    /// Local: Personal (1 host) + Team (2 hosts) + Ops (1 host).
    private func makeLocal() async throws -> LocalVaultRepository {
        let local = try LocalVaultRepository(directory: nil, keyStore: InMemoryLocalVaultKeyStore())
        let personal = try #require(await local.vaults().first)
        try await local.save(.host(Host(vaultID: personal.id, address: "192.0.2.70")))
        for (name, count) in [("Team", 2), ("Ops", 1)] {
            let vault = Vault(id: .random(), name: name, kind: .shared)
            try await local.addVault(vault)
            for index in 0..<count { try await local.save(.host(Host(vaultID: vault.id, address: "192.0.2.\(80 + index)"))) }
        }
        return local
    }

    @Test func retryAfterVaultCreatedButNotRecordedMakesOneSharedVault() async throws {
        let local = try await makeLocal()
        let account = Vault(id: .random(), name: "Personal", kind: .personal)
        let remote = InMemoryVaultRepository(vaults: [account])
        let journal = MemoryJournalStore()
        let lostOnce = Mutex(true)
        let create: @Sendable (String) async throws -> VaultID = { name in
            let vault = Vault(id: .random(), name: name, kind: .shared)
            await remote.addVault(vault)
            // The server created it, but the answer never arrived.
            if lostOnce.withLock({ let first = $0; $0 = false; return first }) { throw Injected() }
            return vault.id
        }

        await #expect(throws: Injected.self) {
            try await LocalVaultMigration.migrateAll(from: local, to: remote, personal: account.id, journal: journal, createVault: create)
        }
        let result = try await LocalVaultMigration.migrateAll(
            from: local, to: remote, personal: account.id, journal: journal, createVault: create
        )

        let shared = await remote.vaults().filter { $0.kind == .shared }
        #expect(shared.map(\.name).sorted() == ["Ops", "Team"])
        for vault in shared {
            let expected = vault.name == "Team" ? 2 : 1
            #expect(try await remote.snapshot(of: vault.id).hosts.count == expected)
        }
        #expect(try await remote.snapshot(of: account.id).hosts.count == 1)
        #expect(result.vaults == 1) // only Ops is created by the retry
    }

    @Test func retryAfterItemFailureSkipsWrittenItemsAndReusesVault() async throws {
        let local = try await makeLocal()
        let account = Vault(id: .random(), name: "Personal", kind: .personal)
        let inner = InMemoryVaultRepository(vaults: [account])
        // Save #1 = personal host, #2 = first Team host, #3 fails (second Team host).
        let remote = FlakyRepository(inner, failAt: 3)
        let journal = MemoryJournalStore()
        let create: @Sendable (String) async throws -> VaultID = { name in
            let vault = Vault(id: .random(), name: name, kind: .shared)
            await inner.addVault(vault)
            return vault.id
        }

        await #expect(throws: Injected.self) {
            try await LocalVaultMigration.migrateAll(from: local, to: remote, personal: account.id, journal: journal, createVault: create)
        }
        try await LocalVaultMigration.migrateAll(from: local, to: remote, personal: account.id, journal: journal, createVault: create)

        let shared = await inner.vaults().filter { $0.kind == .shared }
        #expect(shared.map(\.name).sorted() == ["Ops", "Team"])
        let team = try #require(shared.first { $0.name == "Team" })
        #expect(try await inner.snapshot(of: team.id).hosts.count == 2)
        #expect(await remote.writes == 4) // every item written exactly once
        journal.clear()
        #expect(journal.load() == MigrationJournal())
    }
}
