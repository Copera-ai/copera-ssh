import APIKit
import Foundation
import GRDB
import TermioCore
import VaultCrypto

// What only a person decides: changes that are not sent by themselves (`docs/E2E-vaults.md` §9.3),
// and items that do not open (§8.4).
extension SyncedVaultRepository {
    // MARK: Kept and refused changes

    /// Refused changes and those from before this user lost a vault, per vault.
    public func orphanedChanges() -> [OrphanedChanges] {
        runtimes.keys.sorted { $0.rawValue < $1.rawValue }.compactMap { vault in
            runtimes[vault].flatMap { try? orphans(of: $0) }
        }
    }

    /// "Send to <vault>" and "Try again". A change whose item has another version by now is sent
    /// only when it is in `replace`; else it goes on waiting. Of several changes of one item only the
    /// first goes, whatever was chosen: the person has not seen the others next to it. They wait, and
    /// show that the item changed.
    /// - Parameters:
    ///   - replace: the changes the person chose to put in the place of the current version.
    ///   - items: only the changes of these; nil for all.
    public func sendOrphanedChanges(
        of vault: VaultID, replacing replace: Set<OrphanedChange.ID> = [], only items: Set<ItemID>? = nil
    ) throws {
        try requireWritable(vault)
        guard let runtime = runtimes[vault], let orphans = try orphans(of: runtime) else { return }
        guard orphans.canSend else { throw SyncError.invalidState("not up to date") }
        let chosen = Set(orphans.changes.filter { !$0.hasChangedSince || replace.contains($0.id) }.map(\.id))
        func isWanted(_ id: String) -> Bool { items.map { items in ItemID(string: id).map(items.contains) == true } ?? true }
        try cache.write { db in
            let outbox = try db.outbox(vaultId: vault.rawValue)
            var taken = Set(outbox.filter { $0.state != .pending }.map(\.itemId))
            for entry in outbox where chosen.contains(entry.changeId) && isWanted(entry.itemId) {
                var sent = entry
                sent.state = .pending
                sent.bringUpToDate()
                try sent.update(db)
            }
            for kept in try db.kept(vaultId: vault.rawValue) where chosen.contains(kept.changeId) && isWanted(kept.itemId) {
                guard let itemId = ItemID(string: kept.itemId) else { continue }
                let document = ItemCodec.open(kept.version, itemId: itemId, vaultId: vault, keys: runtime.keys)
                if document == nil, kept.blob != nil { continue } // Its key is not here: it stays.
                // What is shown for an item that does not open is not what the server has.
                let isUnreadable = try db.item(vaultId: vault.rawValue, itemId: kept.itemId)?.unreadable == true
                let isSame = try document == currentDocument(of: itemId, in: runtime, db: db)
                if taken.contains(kept.itemId) {
                    guard isSame else { continue }
                } else if isUnreadable || !isSame {
                    taken.insert(kept.itemId)
                    try enqueue((itemId, document), in: runtime, replacesUnreadable: true, db: db)
                }
                try db.deleteKept(id: kept.id)
            }
        }
        showStored(vault)
        schedulePush()
    }

    /// "Copy to another vault": the items get new ids in `destination`, without their references
    /// (§10), and are then discarded with the deletes. What this app cannot copy, because it does
    /// not know the kind or has no key, goes on waiting.
    /// - Parameter changes: the ones the person saw. One refused since is not among them, and stays.
    public func copyOrphanedChanges(of vault: VaultID, to destination: VaultID, changes: Set<OrphanedChange.ID>) throws {
        var target = try snapshot(of: destination)
        guard let runtime = runtimes[vault], let orphans = try orphans(of: runtime) else { return }
        var done: [OrphanedChange.ID] = []
        for change in orphans.changes where changes.contains(change.id) {
            if !change.isDelete {
                guard let item = change.item else { continue }
                if let copy = Self.detach(item, to: destination) {
                    SnapshotRules.put(copy, into: &target)
                } else if case let .unknown(_, _, document) = item, TagList.isTagList(document) {
                    // The tags travel with their hosts.
                } else {
                    continue
                }
            }
            done.append(change.id)
        }
        try commit([target], also: { try self.deleteOrphans(done, of: runtime, db: $0) })
        afterDiscard(vault)
    }

    /// "Discard".
    /// - Parameter changes: the ones the person saw. One refused since is not among them, and stays.
    public func discardOrphanedChanges(of vault: VaultID, changes: Set<OrphanedChange.ID>) throws {
        guard let runtime = runtimes[vault], let orphans = try orphans(of: runtime) else { return }
        let chosen = orphans.changes.map(\.id).filter(changes.contains)
        let stopped = try cache.write { try deleteOrphans(chosen, of: runtime, db: $0) }
        show(stopped)
        afterDiscard(vault)
    }

    private func orphans(of runtime: VaultRuntime) throws -> OrphanedChanges? {
        // A pending member has no access either; what waits goes out by itself once they have it again.
        let isPending = !runtime.removed && runtime.info.me.state == .pending
        let lostAccess = runtime.removed || isPending
        let changes: [OrphanedChange] = try cache.read { db in
            let kept = try db.kept(vaultId: runtime.info.id).compactMap { kept -> OrphanedChange? in
                guard let itemId = ItemID(string: kept.itemId) else { return nil }
                return try OrphanedChange(
                    id: kept.changeId, reason: lostAccess ? .lostAccess : .earlierAccess,
                    item: decode(kept.blob == nil ? kept.base : kept.version, itemId: itemId, runtime: runtime),
                    isDelete: kept.blob == nil, hasChangedSince: hasChanged(kept, itemId: itemId, runtime: runtime, db: db)
                )
            }
            let refused = try db.outbox(vaultId: runtime.info.id).compactMap { entry -> OrphanedChange? in
                guard isPending || entry.state != .pending, let itemId = ItemID(string: entry.itemId) else { return nil }
                let server = try db.item(vaultId: entry.vaultId, itemId: entry.itemId)
                let shown = entry.blob == nil ? server?.readable : entry.version
                return OrphanedChange(
                    id: entry.changeId, reason: isPending ? .lostAccess : entry.state.reason,
                    item: decode(shown, itemId: itemId, runtime: runtime),
                    isDelete: entry.blob == nil,
                    hasChangedSince: entry.isBehind || entry.state == .unreadable || server?.unreadable == true
                )
            }
            return kept + refused
        }
        guard !changes.isEmpty else { return nil }
        return OrphanedChanges(
            vault: runtime.snapshot.vault, changes: changes, lostAccess: lostAccess,
            canSend: !runtime.isReadOnly && runtime.hasCurrentKey && runtime.cursor >= runtime.info.changeSeq
        )
    }

    private func decode(_ version: SealedVersion?, itemId: ItemID, runtime: VaultRuntime) -> VaultItem? {
        ItemCodec.open(version, itemId: itemId, vaultId: runtime.id, keys: runtime.keys)
            .map { ItemDocument.decode($0, id: itemId, vaultID: runtime.id) }
    }

    /// By content: a rotation gives every item a new revision without changing it. A version that
    /// does not open, on either side, counts as changed.
    private func hasChanged(_ kept: KeptRecord, itemId: ItemID, runtime: VaultRuntime, db: Database) throws -> Bool {
        let server = try db.item(vaultId: kept.vaultId, itemId: kept.itemId)
        if server?.unreadable == true { return true }
        // Sending the change would bring back an item deleted since.
        if kept.base == nil, kept.blob != nil, server?.deleted == true { return true }
        let base = ItemCodec.open(kept.base, itemId: itemId, vaultId: runtime.id, keys: runtime.keys)
        if base == nil, kept.base != nil { return true }
        return try base != currentDocument(of: itemId, in: runtime, db: db)
    }

    /// What the vault shows for an item: this user's change, or what the server has.
    private func currentDocument(of itemId: ItemID, in runtime: VaultRuntime, db: Database) throws -> ItemCodec.Document? {
        let shown = if let entry = try db.outboxEntry(vaultId: runtime.info.id, itemId: itemId.string) {
            entry.version
        } else {
            try db.item(vaultId: runtime.info.id, itemId: itemId.string)?.readable
        }
        return ItemCodec.open(shown, itemId: itemId, vaultId: runtime.id, keys: runtime.keys)
    }

    /// A removed vault goes with its last change. A move that waited for one of them ends.
    private func deleteOrphans(_ ids: [OrphanedChange.ID], of runtime: VaultRuntime, db: Database) throws -> Set<StoppedMove> {
        var stopped: Set<StoppedMove> = []
        for id in ids where id.isKept { try db.deleteKept(id: id.rowId) }
        for entry in try db.outbox(vaultId: runtime.info.id) where ids.contains(entry.changeId) {
            try db.deleteOutbox(id: entry.id)
            try db.keepMoved(vaultId: entry.vaultId, itemId: entry.itemId)
            try stopped.formUnion(stopMoves(db.movesWaiting(for: entry.vaultId, itemId: entry.itemId), db: db))
        }
        if runtime.removed, try db.unsentCount(vaultId: runtime.info.id) == 0 { try db.deleteVault(runtime.info.id) }
        return stopped
    }

    /// The memory follows what `deleteOrphans` stored.
    private func afterDiscard(_ vault: VaultID) {
        if runtimes[vault]?.removed == true, (try? cache.read { try $0.unsentCount(vaultId: vault.rawValue) }) == 0 {
            runtimes[vault] = nil
            post(.statusChanged(vault))
        } else {
            showStored(vault)
        }
    }

    func showStored(_ vault: VaultID) {
        rebuildSnapshot(vault)
        notifyChange(vault)
        post(.statusChanged(vault))
    }

    /// The same item with a new id in another vault, without references to items that do not travel;
    /// nil for a kind this app does not know.
    private static func detach(_ item: VaultItem, to destination: VaultID) -> VaultItem? {
        switch item {
        case var .host(host):
            host.id = .random()
            host.vaultID = destination
            host.parentID = nil
            host.keyID = nil
            host.extras["jumpHostIds"] = nil
            return .host(host)
        case var .group(group):
            group.id = .random()
            group.vaultID = destination
            group.parentID = nil
            group.keyID = nil
            group.extras["jumpHostIds"] = nil
            return .group(group)
        case var .key(key):
            key.id = .random()
            key.vaultID = destination
            return .key(key)
        case var .knownHost(knownHost):
            knownHost.id = .random()
            knownHost.vaultID = destination
            return .knownHost(knownHost)
        case .unknown:
            return nil
        }
    }

    // MARK: Items that do not open

    /// The items of a vault that do not open on this Mac. One with a change of this user waiting is
    /// not listed.
    public func unreadableItems(of vault: VaultID) throws -> [UnreadableItem] {
        guard let runtime = runtimes[vault] else { throw VaultRepositoryError.vaultNotFound(vault) }
        return try cache.read { try unreadable(in: runtime, db: $0) }.compactMap { record in
            guard let itemId = ItemID(string: record.itemId) else { return nil }
            return UnreadableItem(id: itemId, lastReadable: decode(record.readable, itemId: itemId, runtime: runtime))
        }
    }

    /// "Restore the last readable version", after a confirmation: an edit like any other. Items that
    /// never opened stay as they are.
    public func restoreUnreadableItems(_ ids: Set<ItemID>, in vault: VaultID) throws {
        try replaceUnreadable(ids, in: vault) { record, itemId, runtime in
            ItemCodec.open(record.readable, itemId: itemId, vaultId: vault, keys: runtime.keys).map { (itemId, $0) }
        }
    }

    /// "Delete", after a confirmation: for everyone in the vault.
    public func deleteUnreadableItems(_ ids: Set<ItemID>, in vault: VaultID) throws {
        try replaceUnreadable(ids, in: vault) { _, itemId, _ in (itemId, nil) }
    }

    private func replaceUnreadable(
        _ ids: Set<ItemID>, in vault: VaultID, with replacement: (ItemRecord, ItemID, VaultRuntime) -> VaultEdits.Write?
    ) throws {
        try requireWritable(vault)
        guard let runtime = runtimes[vault] else { return }
        try cache.write { db in
            for record in try unreadable(in: runtime, db: db) {
                guard let itemId = ItemID(string: record.itemId), ids.contains(itemId),
                      let write = replacement(record, itemId, runtime) else { continue }
                try enqueue(write, in: runtime, replacesUnreadable: true, db: db)
            }
        }
        showStored(vault)
        schedulePush()
    }

    private func unreadable(in runtime: VaultRuntime, db: Database) throws -> [ItemRecord] {
        runtime.oldestVisibleKeyVersion == nil ? [] : try db.unreadableItems(vaultId: runtime.info.id)
    }
}

private extension OutboxRecord {
    var changeId: OrphanedChange.ID { OrphanedChange.ID(isKept: false, rowId: id ?? 0) }
}

private extension KeptRecord {
    var changeId: OrphanedChange.ID { OrphanedChange.ID(isKept: true, rowId: id ?? 0) }
}

private extension OutboxState {
    var reason: OrphanReason {
        switch self {
        case .readOnly: .readOnly
        case .limitExceeded: .limitExceeded
        case .tooLarge: .tooLarge
        case .unreadable: .unreadable
        case .pending, .invalid: .invalid
        }
    }
}
