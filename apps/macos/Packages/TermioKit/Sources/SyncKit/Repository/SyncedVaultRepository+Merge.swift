import Foundation
import GRDB
import TermioCore
import VaultCrypto

// Unsent edits on top of newer server versions (`docs/E2E.md` §8.4, `docs/E2E-vaults.md` §8.4).
extension SyncedVaultRepository {
    /// By plaintext, readable or not: a rotation seals the same bytes again, and carries as it is
    /// what it cannot open.
    func samePlaintext(_ one: SealedVersion, _ other: SealedVersion, itemId: ItemID, runtime: VaultRuntime) -> Bool {
        if one.blob == other.blob { return true }
        guard let first = ItemCodec.openBytes(one, itemId: itemId, vaultId: runtime.id, keys: runtime.keys) else { return false }
        return first == ItemCodec.openBytes(other, itemId: itemId, vaultId: runtime.id, keys: runtime.keys)
    }

    private func isSameUnreadable(_ source: ItemRecord?, _ received: ItemRecord, itemId: ItemID, runtime: VaultRuntime) -> Bool {
        guard let source, source.unreadable, let known = source.blob, let blob = received.blob else { return false }
        return samePlaintext(
            SealedVersion(keyVersion: source.keyVersion, blob: known), SealedVersion(keyVersion: received.keyVersion, blob: blob),
            itemId: itemId, runtime: runtime
        )
    }

    /// The version the change was made on, sealed again, or one this device sent itself.
    private func isOwn(_ received: ItemRecord, source: ItemRecord?, itemId: ItemID, runtime: VaultRuntime) -> Bool {
        guard !received.deleted, !received.unreadable, let new = received.readable, let old = source?.readable else { return false }
        return samePlaintext(old, new, itemId: itemId, runtime: runtime)
    }

    /// Puts an unsent edit, waiting or refused, on top of a newer server version. The edit wins on
    /// the fields it changed; it brings a deleted item back; a local delete stays a delete.
    /// - Parameters:
    ///   - received: the newer version.
    ///   - remote: its content; nil when it is deleted or does not open.
    ///   - source: the server version the edit was made on.
    func rebase( // swiftlint:disable:this function_parameter_count
        _ entry: OutboxRecord, on received: ItemRecord, remote: ItemCodec.Document?, source: ItemRecord?, itemId: ItemID,
        runtime: VaultRuntime, db: Database
    ) throws {
        if entry.yields, entry.blob != nil, !isOwn(received, source: source, itemId: itemId, runtime: runtime) {
            return try db.deleteOutbox(id: entry.id)
        }
        var rebased = entry
        rebased.baseRev = received.rev
        rebased.edits += 1
        guard entry.blob != nil else {
            if received.deleted { try db.deleteOutbox(id: entry.id) } else { try rebased.update(db) } // Deleted on both sides.
            return
        }
        if received.unreadable, isSameUnreadable(source, received, itemId: itemId, runtime: runtime) { return try rebased.update(db) }
        if !entry.isBehind { rebased.putBehind(source?.readable) }
        if received.unreadable {
            // Sending it would replace what someone else wrote and this app cannot show: a person
            // decides (§8.4), once for each version. A rotation keeps the same one.
            if entry.state == .pending { rebased.state = .unreadable }
            return try rebased.update(db)
        }
        // This version may be the one it goes with.
        if entry.state == .unreadable || (entry.state == .tooLarge && entry.isBehind) { rebased.state = .pending }
        try merge(rebased, with: remote, itemId: itemId, runtime: runtime, db: db)
    }

    /// Merges a change that is behind with the cached version of its item, when that one opens.
    func mergeAgain(_ entry: OutboxRecord, itemId: ItemID, runtime: VaultRuntime, db: Database) throws {
        let server = try db.item(vaultId: entry.vaultId, itemId: entry.itemId)
        if server?.unreadable == true {
            var held = entry
            held.state = .unreadable
            return try held.update(db)
        }
        let remote = ItemCodec.open(server?.readable, itemId: itemId, vaultId: runtime.id, keys: runtime.keys)
        if remote == nil, server?.deleted == false { return try entry.update(db) } // Its key is not here.
        try merge(entry, with: remote, itemId: itemId, runtime: runtime, db: db)
    }

    /// Stores a change that is behind on top of `remote`, or drops it when nothing is left to send.
    /// It stays behind, with the version it was made on, when a key is missing or both sides
    /// together do not fit.
    private func merge(
        _ entry: OutboxRecord, with remote: ItemCodec.Document?, itemId: ItemID, runtime: VaultRuntime, db: Database
    ) throws {
        let local = ItemCodec.open(entry.version, itemId: itemId, vaultId: runtime.id, keys: runtime.keys)
        let before = ItemCodec.open(entry.base, itemId: itemId, vaultId: runtime.id, keys: runtime.keys)
        guard let local, before != nil || entry.base == nil, let key = runtime.currentKey else { return try entry.update(db) }
        let merged = remote.map { ItemMerge.merge(base: before, local: local, remote: $0) } ?? local
        if merged == remote { return try db.deleteOutbox(id: entry.id) }
        var result = entry
        do {
            result.blob = try ItemCodec.seal(
                merged, itemId: itemId, cipher: ItemCipher(vaultId: Codec.vaultObjectId(runtime.id), vaultKey: key)
            )
            result.keyVersion = key.keyVersion
            result.bringUpToDate()
        } catch SyncError.itemTooLarge {
            result.state = .tooLarge // Each side fits, both together do not.
        }
        try result.update(db)
    }
}
