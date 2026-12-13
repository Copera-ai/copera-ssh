import Foundation
import TermioCore

/// The repository `VaultStore` talks to. It forwards to one backend at a time: the in-memory
/// "Local only" repository while signed out, the synced repository once the account is ready.
/// Swapping emits a vault-agnostic change so every subscriber reloads.
actor RoutingVaultRepository: VaultRepository {
    private(set) var current: any VaultRepository
    private var subscribers: [UUID: AsyncStream<VaultChange>.Continuation] = [:]
    private var forwarder: Task<Void, Never>?

    init(_ initial: any VaultRepository) {
        current = initial
    }

    /// Makes `backend` the live repository and tells every subscriber to reload.
    func use(_ backend: any VaultRepository) async {
        current = backend
        forwarder?.cancel()
        forwarder = nil
        if !subscribers.isEmpty { await startForwarding() }
        broadcast(VaultChange(vaultID: nil))
    }

    // MARK: VaultRepository

    func vaults() async -> [Vault] { await current.vaults() }
    func snapshot(of vault: VaultID) async throws -> VaultSnapshot { try await current.snapshot(of: vault) }
    func save(_ item: VaultItem) async throws { try await current.save(item) }
    func remove(_ ids: [ItemID], in vault: VaultID) async throws { try await current.remove(ids, in: vault) }
    func transfer(_ request: TransferRequest) async throws -> [ItemID: ItemID] { try await current.transfer(request) }
    func addTag(_ tag: String, in vault: VaultID) async throws { try await current.addTag(tag, in: vault) }
    func renameTag(_ tag: String, to newName: String, in vault: VaultID) async throws {
        try await current.renameTag(tag, to: newName, in: vault)
    }

    func deleteTag(_ tag: String, in vault: VaultID) async throws { try await current.deleteTag(tag, in: vault) }

    func changes() async -> AsyncStream<VaultChange> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: VaultChange.self, bufferingPolicy: .bufferingNewest(32))
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        if forwarder == nil { await startForwarding() }
        return stream
    }

    // MARK: Private

    private func unsubscribe(_ id: UUID) { subscribers[id] = nil }

    private func broadcast(_ change: VaultChange) {
        for continuation in subscribers.values { continuation.yield(change) }
    }

    private func startForwarding() async {
        let stream = await current.changes()
        forwarder = Task { [weak self] in
            for await change in stream {
                guard !Task.isCancelled else { return }
                await self?.broadcast(change)
            }
        }
    }
}
