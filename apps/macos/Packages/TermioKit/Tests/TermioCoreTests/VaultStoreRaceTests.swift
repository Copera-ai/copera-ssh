import Foundation
@testable import TermioCore
import Testing

/// What the user does while the repository is still answering.
@MainActor
struct VaultStoreRaceTests {
    let personal = Fixture.vault("Vault Personal", kind: .personal)
    let shared = Fixture.vault("Vault Shared", kind: .shared)

    @Test func aReloadThatEndsAfterSwitchingVaultsDoesNotBringTheOldOneBack() async {
        let repository = SlowRepository(vaults: [personal, shared])
        let store = VaultStore(repository: repository, placeholder: personal)
        await store.start(selecting: personal.id)
        await repository.holdSnapshots(of: personal.id)
        let reload = Task { await store.reload() }
        await repository.waitUntilHeld()
        await store.switchVault(to: shared.id)
        await repository.release()
        await reload.value
        #expect(store.currentVaultID == shared.id)
    }

    @Test func aSaveThatFailsKeepsTheNewerEdit() async throws {
        let repository = SlowRepository(vaults: [personal, shared])
        let store = VaultStore(repository: repository, placeholder: personal)
        store.saveDelay = .seconds(60)
        await store.start(selecting: personal.id)
        var host = Host(vaultID: personal.id, address: "web.example.com", label: "First")
        await repository.failNextSave()
        let first = host
        let save = Task { await store.save(.host(first)) }
        await repository.waitUntilHeld()
        host.label = "Newer"
        store.update(.host(host))
        await repository.release()
        await save.value
        #expect(store.lastError == "Disk full.")
        #expect(store.snapshot.hosts[host.id]?.label == "Newer")
        #expect(store.saveStatus[host.id] == .saving)

        await store.flushPendingSaves()
        #expect(try await repository.snapshot(of: personal.id).hosts[host.id]?.label == "Newer")
        #expect(store.saveStatus[host.id] == .saved)
    }
}

/// An in-memory repository that a test can stop in the middle of a call.
private actor SlowRepository: VaultRepository {
    struct DiskFull: LocalizedError {
        var errorDescription: String? { "Disk full." }
    }

    private let inner: InMemoryVaultRepository
    private var heldVault: VaultID?
    private var failsNextSave = false
    private var held: CheckedContinuation<Void, Never>?
    private var watcher: CheckedContinuation<Void, Never>?

    init(vaults: [Vault]) { inner = InMemoryVaultRepository(vaults: vaults) }

    func holdSnapshots(of vault: VaultID) { heldVault = vault }
    func failNextSave() { failsNextSave = true }

    func waitUntilHeld() async {
        if held == nil { await withCheckedContinuation { watcher = $0 } }
    }

    func release() {
        heldVault = nil
        held?.resume()
        held = nil
    }

    private func hold() async {
        await withCheckedContinuation { continuation in
            held = continuation
            watcher?.resume()
            watcher = nil
        }
    }

    func vaults() async -> [Vault] { await inner.vaults() }

    func snapshot(of vault: VaultID) async throws -> VaultSnapshot {
        if vault == heldVault { await hold() }
        return try await inner.snapshot(of: vault)
    }

    func save(_ item: VaultItem) async throws {
        if failsNextSave {
            failsNextSave = false
            await hold()
            throw DiskFull()
        }
        try await inner.save(item)
    }

    func remove(_ ids: [ItemID], in vault: VaultID) async throws { try await inner.remove(ids, in: vault) }
    func addTag(_ tag: String, in vault: VaultID) async throws { try await inner.addTag(tag, in: vault) }
    func renameTag(_ tag: String, to newName: String, in vault: VaultID) async throws {
        try await inner.renameTag(tag, to: newName, in: vault)
    }

    func deleteTag(_ tag: String, in vault: VaultID) async throws { try await inner.deleteTag(tag, in: vault) }
    func transfer(_ request: TransferRequest) async throws -> [ItemID: ItemID] { try await inner.transfer(request) }
    func changes() async -> AsyncStream<VaultChange> { await inner.changes() }
}
