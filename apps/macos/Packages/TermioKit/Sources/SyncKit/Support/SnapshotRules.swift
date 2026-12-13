import Foundation
import TermioCore

/// The edit rules of `VaultRepository` (reference validation, group removal, tag registry,
/// transfer id rewriting). They are TermioCore's own (`InMemoryVaultRepository`), shared at
/// package level, so the synced repository behaves exactly like the in-memory one.
enum SnapshotRules {
    static func validate(_ item: VaultItem, in snapshot: VaultSnapshot) throws {
        try InMemoryVaultRepository.validate(item, in: snapshot)
    }

    static func put(_ item: VaultItem, into snapshot: inout VaultSnapshot) {
        InMemoryVaultRepository.put(item, into: &snapshot)
    }

    static func remove(_ ids: [ItemID], from snapshot: inout VaultSnapshot) {
        InMemoryVaultRepository.remove(ids, from: &snapshot)
    }

    static func register(_ tags: [String], in snapshot: inout VaultSnapshot) {
        InMemoryVaultRepository.register(tags, in: &snapshot)
    }

    /// Expands and rewrites a transfer (§10): returns the items to write into `destination`
    /// and old id → new id.
    static func planTransfer(_ request: TransferRequest, source: VaultSnapshot) throws -> (items: [VaultItem], moved: [VaultItem], idMap: [ItemID: ItemID]) {
        var plan = VaultTransferPlan(source: source, sameVault: request.source == request.destination, policy: request.keys)
        let moved = try plan.expand(request.ids)
        let written = plan.rewrite(moved, into: request.destination, parent: request.destinationParent)
        return (written, moved, plan.idMap)
    }
}
