import APIKit
import Foundation
import TermioCore
import VaultCrypto

extension SyncedVaultRepository {
    /// Pushes pending outbox entries in creation order (so a move writes its destination before
    /// it tombstones the source, §10). Conflicts pull and rebase, then retry; a rotation the
    /// entry was sealed before is followed (§9.3); refusals are kept and shown, never dropped.
    func pushOutbox() async throws {
        var skipped: Set<Int64> = []
        var conflicts: [Int64: Int] = [:]
        while let entry = try cache.outbox(state: .pending).first(where: { $0.id.map { !skipped.contains($0) } ?? false }),
              let entryId = entry.id {
            guard let vault = VaultID(entry.vaultId), let runtime = runtimes[vault], !runtime.removed else {
                var orphan = entry
                orphan.state = .noAccess
                try cache.updateOutbox(orphan)
                continue
            }
            if runtime.isReadOnly {
                if runtime.info.me.role == .viewer {
                    var refused = entry
                    refused.state = .readOnly
                    try cache.updateOutbox(refused)
                }
                skipped.insert(entryId)
                continue
            }
            do {
                try await push(entry, runtime: runtime)
            } catch let error as APIError {
                switch error.code {
                case .versionConflict, .keyVersionMismatch:
                    conflicts[entryId, default: 0] += 1
                    if conflicts[entryId, default: 0] > 3 {
                        skipped.insert(entryId)
                        continue
                    }
                    if error.code == .keyVersionMismatch { try await refreshVaultInfo(vault) }
                    try await pull(vault)
                case .readOnly:
                    try setState(.readOnly, of: entry)
                    runtimes[vault]?.info.me.role = .viewer
                    post(.statusChanged(vault))
                case .notFound, .forbidden:
                    engine.wantsRefresh = true
                    skipped.insert(entryId)
                case .limitExceeded, .validationError:
                    try setState(.rejected, of: entry)
                default:
                    throw error
                }
            }
        }
    }

    private func setState(_ state: OutboxState, of entry: OutboxRecord) throws {
        guard var current = try cache.outboxEntry(vaultId: entry.vaultId, itemId: entry.itemId) else { return }
        current.state = state
        try cache.updateOutbox(current)
    }

    private func push(_ original: OutboxRecord, runtime: VaultRuntime) async throws {
        guard let itemId = ItemID(string: original.itemId) else {
            if let id = original.id { try cache.deleteOutbox(id: id) }
            return
        }
        let entry = try resealIfNeeded(original, runtime: runtime, itemId: itemId)
        let envelope: APIItemEnvelope
        if let blob = entry.blob {
            envelope = try await api.putItem(
                vaultId: entry.vaultId, itemId: entry.itemId,
                APIPutItemRequest(baseRev: entry.baseRev, keyVersion: entry.keyVersion, blob: blob.base64URLString)
            )
        } else {
            if entry.baseRev == 0 {
                if let id = entry.id { try cache.deleteOutbox(id: id) }
                return
            }
            envelope = try await api.deleteItem(vaultId: entry.vaultId, itemId: entry.itemId, baseRev: entry.baseRev)
        }
        let latest = try cache.outboxEntry(vaultId: entry.vaultId, itemId: entry.itemId)
        let editedMeanwhile = latest.flatMap { $0.edits != entry.edits ? $0 : nil }
        let record = ItemRecord(
            vaultId: entry.vaultId, itemId: entry.itemId, rev: envelope.rev, seq: envelope.seq, keyVersion: envelope.keyVersion,
            blob: envelope.deleted ? nil : (envelope.blob.flatMap { Data(base64URL: $0) } ?? entry.blob), deleted: envelope.deleted
        )
        try cache.completePush(entry: entry, envelope: record, editedMeanwhile: editedMeanwhile)
        if let vault = VaultID(entry.vaultId) { post(.statusChanged(vault)) }
    }

    /// An entry sealed under an older key (written before a rotation reached us) is re-sealed
    /// under the current key; writers seal only under `localMaxKeyVersion` (§8.4).
    private func resealIfNeeded(_ entry: OutboxRecord, runtime: VaultRuntime, itemId: ItemID) throws -> OutboxRecord {
        guard let blob = entry.blob, let current = runtime.currentKey, entry.keyVersion != current.keyVersion else { return entry }
        let objectId = try Codec.vaultObjectId(runtime.id)
        guard let old = runtime.keys[entry.keyVersion] else { throw SyncError.vaultKeyUnavailable(runtime.id) }
        let document = try ItemCodec.open(blob, itemId: itemId, keyVersion: entry.keyVersion, cipher: ItemCipher(vaultId: objectId, vaultKey: old))
        var updated = entry
        updated.blob = try ItemCodec.seal(document, itemId: itemId, cipher: ItemCipher(vaultId: objectId, vaultKey: current))
        updated.keyVersion = current.keyVersion
        try cache.updateOutbox(updated)
        return updated
    }

    // MARK: Orphaned changes (§9.3)

    /// Outbox entries the server will not take: "You no longer have access to <vault>. N
    /// unsynced changes" (or read-only), decrypted for "Copy to another vault".
    public func orphanedChanges() -> [OrphanedChanges] {
        let entries = ((try? cache.outbox()) ?? []).filter { $0.state == .noAccess || $0.state == .readOnly }
        var result: [OrphanedChanges] = []
        for (vaultId, group) in Dictionary(grouping: entries, by: \.vaultId).sorted(by: { $0.key < $1.key }) {
            guard let vault = VaultID(vaultId), let runtime = runtimes[vault], let objectId = try? Codec.vaultObjectId(vault) else { continue }
            let items: [VaultItem] = group.compactMap { entry in
                guard let blob = entry.blob, let itemId = ItemID(string: entry.itemId), let key = runtime.keys[entry.keyVersion],
                      let document = try? ItemCodec.open(
                        blob, itemId: itemId, keyVersion: entry.keyVersion, cipher: ItemCipher(vaultId: objectId, vaultKey: key)
                      ) else { return nil }
                return ItemDocument.decode(document, id: itemId, vaultID: vault)
            }
            result.append(OrphanedChanges(vault: runtime.snapshot.vault, items: items, lostAccess: runtime.removed))
        }
        return result
    }

    /// "Discard": drops the refused changes of a vault (and the vault's leftovers if it is gone).
    public func discardOrphanedChanges(of vault: VaultID) throws {
        for entry in try cache.outbox(vaultId: vault.rawValue) where entry.state != .pending {
            if let id = entry.id { try cache.deleteOutbox(id: id) }
        }
        if runtimes[vault]?.removed == true {
            try cache.deleteVault(vault.rawValue)
            runtimes[vault] = nil
        }
        post(.statusChanged(vault))
    }

    /// "Copy to another vault": re-creates the refused items in `destination` with new ids
    /// (references to items that do not travel are dropped, §10), then discards them here.
    public func copyOrphanedChanges(of vault: VaultID, to destination: VaultID) throws {
        guard let orphaned = orphanedChanges().first(where: { $0.vault.id == vault }) else { return }
        var target = try snapshot(of: destination)
        for item in orphaned.items {
            switch item {
            case var .host(host):
                host.id = .random()
                host.vaultID = destination
                host.parentID = nil
                host.keyID = nil
                host.extras["jumpHostIds"] = nil
                SnapshotRules.put(.host(host), into: &target)
            case var .group(group):
                group.id = .random()
                group.vaultID = destination
                group.parentID = nil
                group.keyID = nil
                SnapshotRules.put(.group(group), into: &target)
            case var .key(key):
                key.id = .random()
                key.vaultID = destination
                SnapshotRules.put(.key(key), into: &target)
            case var .knownHost(knownHost):
                knownHost.id = .random()
                knownHost.vaultID = destination
                SnapshotRules.put(.knownHost(knownHost), into: &target)
            case .unknown:
                continue
            }
        }
        try commit(target)
        try discardOrphanedChanges(of: vault)
    }
}
