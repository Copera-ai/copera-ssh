import Foundation
import GRDB
import TermioCore

// Moves queued before the cache stored which delete belongs to which copy. They are found by their
// content once, before anything is sent: from then on they wait like any other (`docs/E2E.md` §10).
extension SyncedVaultRepository {
    /// A write that the server never had, or that was set apart.
    private struct Copy {
        let vaultId: String
        let itemId: String
        /// nil when it does not open.
        let document: ItemCodec.Document?
        /// Does not go out by itself.
        let isHeld: Bool
    }

    func linkQueuedMoves() {
        guard (try? cache.metaValue(Database.unlinkedMovesKey)) != nil else { return }
        // Until this is stored no delete goes out: see `nextPending`.
        let changed = try? cache.write { db -> Set<VaultID> in
            var changed: Set<VaultID> = []
            for (vault, runtime) in runtimes where !runtime.removed {
                if try linkMoves(from: runtime, db: db) { changed.insert(vault) }
            }
            try db.execute(sql: "DELETE FROM meta WHERE key = ?", arguments: [Database.unlinkedMovesKey])
            return changed
        }
        for vault in changed ?? [] { rebuildSnapshot(vault) }
    }

    /// True when a delete was taken back.
    private func linkMoves(from runtime: VaultRuntime, db: Database) throws -> Bool {
        let deletes = try db.outbox(vaultId: runtime.info.id).filter { $0.blob == nil }
        var copies = deletes.isEmpty ? [] : try unsentCopies(outside: runtime, db: db)
        var waiting: [(delete: OutboxRecord, document: ItemCodec.Document?)] = try deletes.map { delete in
            let shown = try db.item(vaultId: delete.vaultId, itemId: delete.itemId)?.readable
            return (delete, ItemID(string: delete.itemId).flatMap { ItemCodec.open(shown, itemId: $0, vaultId: runtime.id, keys: runtime.keys) })
        }
        var moves: [String: Int64] = [:]
        var ended: Set<Int64> = []
        // An item edited just before its move is not the same at both ends.
        for isOne in [Self.isSameContent, Self.isLikeIt] {
            var others: [(delete: OutboxRecord, document: ItemCodec.Document?)] = []
            for (delete, document) in waiting {
                guard let index = copies.firstIndex(where: { isOne($0.document, document) }) else {
                    others.append((delete, document))
                    continue
                }
                let copy = copies.remove(at: index)
                // Which ones were moved together is not known: all of them to one vault wait together.
                let id = try moves[copy.vaultId] ?? db.nextMoveId()
                moves[copy.vaultId] = id
                if copy.isHeld { ended.insert(id) }
                try MoveRecord(
                    moveId: id, vaultId: delete.vaultId, itemId: delete.itemId, destinationVaultId: copy.vaultId,
                    destinationItemId: copy.itemId, isRemoved: true
                ).insert(db)
            }
            waiting = others
        }
        // In doubt the item stays: deleting it again costs less than losing it.
        let isUnclear = copies.contains { $0.document == nil }
        let doubtful = copies.isEmpty ? [] : waiting.filter { isUnclear || $0.document == nil }
        for (delete, _) in doubtful { try db.deleteOutbox(id: delete.id) }
        return try !stopMoves(ended.sorted(), db: db).isEmpty || !doubtful.isEmpty
    }

    private func unsentCopies(outside source: VaultRuntime, db: Database) throws -> [Copy] {
        func copy(_ version: SealedVersion?, _ vaultId: String, _ itemId: String, isHeld: Bool) -> Copy? {
            guard let version, vaultId != source.info.id else { return nil }
            var document: ItemCodec.Document?
            if let vault = VaultID(vaultId), let runtime = runtimes[vault], let id = ItemID(string: itemId) {
                document = ItemCodec.open(version, itemId: id, vaultId: vault, keys: runtime.keys)
            }
            return Copy(vaultId: vaultId, itemId: itemId, document: document, isHeld: isHeld)
        }
        let queued = try db.outbox().filter { try db.item(vaultId: $0.vaultId, itemId: $0.itemId) == nil }
            .compactMap { copy($0.version, $0.vaultId, $0.itemId, isHeld: $0.state != .pending) }
        let kept = try runtimes.values.flatMap { try db.kept(vaultId: $0.info.id) }
            .compactMap { copy($0.version, $0.vaultId, $0.itemId, isHeld: true) }
        return queued + kept
    }

    /// A move gives an item a new id, and new references or none.
    private static func isSameContent(_ one: ItemCodec.Document?, _ other: ItemCodec.Document?) -> Bool {
        guard var one, var other else { return false }
        for reference in ["parentId", "keyId", "jumpHostIds"] { (one[reference], other[reference]) = (nil, nil) }
        return one == other
    }

    private static func isLikeIt(_ one: ItemCodec.Document?, _ other: ItemCodec.Document?) -> Bool {
        guard let one, let other, one["kind"] == other["kind"] else { return false }
        return ["address", "label", "name", "publicKey", "hostPattern"].contains { field in
            guard let value = one[field]?.stringValue, !value.isEmpty else { return false }
            return other[field]?.stringValue == value
        }
    }
}
