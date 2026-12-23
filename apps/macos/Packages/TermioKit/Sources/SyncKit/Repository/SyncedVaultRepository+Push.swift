import APIKit
import Foundation
import GRDB
import TermioCore
import VaultCrypto

extension SyncedVaultRepository {
    private static let maxPushConflicts = 3

    /// Pushes pending outbox entries in creation order (so a move writes its destination before
    /// it tombstones the source, §10). A conflict pulls, rebases and tries again; a refused entry is
    /// kept and shown, never dropped (§9.3).
    func pushOutbox() async throws {
        var last: Int64 = 0 // Entries up to this one are done for this round.
        var current: Int64 = 0
        var conflicts = 0
        while let entry = try cache.read({ try $0.nextPending(after: last) }), let id = entry.id {
            if id != current { (current, conflicts) = (id, 0) }
            guard let vault = VaultID(entry.vaultId), let runtime = runtimes[vault], !runtime.removed else {
                last = id // Its changes were set apart when it was closed.
                continue
            }
            if runtime.isReadOnly {
                if runtime.info.me.role == .viewer { try refuse(entry, .readOnly) }
                last = id
                continue
            }
            do {
                if try await !push(entry, to: vault) { last = id }
            } catch let error as APIError {
                if let state = Self.refusal(error.code) {
                    try refuse(entry, state)
                    if state == .readOnly { engine.wantsRefresh = true } // The role changed.
                    continue
                }
                switch error.code {
                case .versionConflict, .keyVersionMismatch:
                    conflicts += 1
                    if conflicts > Self.maxPushConflicts {
                        last = id
                        continue
                    }
                    if error.code == .keyVersionMismatch { try await refreshVaultInfo(vault) }
                    try await pull(vault)
                case .notFound, .forbidden, .pendingMember:
                    engine.wantsRefresh = true
                    last = id
                default: throw error
                }
            }
        }
    }

    /// The lasting reasons to refuse a write: the entry waits for a person.
    private static func refusal(_ code: APIErrorCode) -> OutboxState? {
        switch code {
        case .readOnly: .readOnly
        case .limitExceeded: .limitExceeded
        case .validationError: .invalid
        case .payloadTooLarge: .tooLarge
        default: nil
        }
    }

    private func refuse(_ entry: OutboxRecord, _ state: OutboxState) throws {
        let stopped: Set<StoppedMove> = try cache.write { db in
            try db.setOutboxState(entry, state)
            guard try db.outboxEntry(vaultId: entry.vaultId, itemId: entry.itemId)?.state == state else { return [] }
            return try stopMoves(db.movesWaiting(for: entry.vaultId, itemId: entry.itemId), db: db)
        }
        show(stopped)
        if let vault = VaultID(entry.vaultId) { post(.statusChanged(vault)) }
    }

    /// False when the entry cannot be sealed under the current key, or is still behind: it stays.
    private func push(_ chosen: OutboxRecord, to vault: VaultID) async throws -> Bool {
        guard let runtime = runtimes[vault], let itemId = ItemID(string: chosen.itemId) else { return false }
        var latest = chosen
        if chosen.isBehind {
            let merged = try cache.write { db in
                try mergeAgain(chosen, itemId: itemId, runtime: runtime, db: db)
                return try db.outboxEntry(vaultId: chosen.vaultId, itemId: chosen.itemId)
            }
            showStored(vault)
            guard let merged else { return true } // Nothing was left to send.
            guard !merged.isBehind, merged.state == .pending else { return false }
            latest = merged
        }
        guard let entry = try reseal(latest, itemId: itemId, runtime: runtime) else { return false }
        let isFirstTry = try cache.write { db in
            try entry.version.map { try db.addSent(vaultId: entry.vaultId, itemId: entry.itemId, version: $0) } ?? false
        }
        let envelope: APIItemEnvelope
        do {
            if let blob = entry.blob {
                envelope = try await api.putItem(
                    vaultId: entry.vaultId, itemId: entry.itemId,
                    APIPutItemRequest(baseRev: entry.baseRev, keyVersion: entry.keyVersion, blob: blob.base64URLString)
                )
            } else {
                envelope = try await api.deleteItem(vaultId: entry.vaultId, itemId: entry.itemId, baseRev: entry.baseRev)
            }
        } catch {
            if isFirstTry, LostAnswer.isSettled(error) { try forgetSent(entry, itemId: itemId, vault: vault) }
            throw error
        }
        // What was sent, not the server's echo of it.
        let accepted = ItemRecord(
            vaultId: entry.vaultId, itemId: entry.itemId, rev: envelope.rev, seq: envelope.seq, keyVersion: entry.keyVersion,
            blob: entry.blob, deleted: entry.blob == nil
        )
        let hasReleased = try cache.write { db in
            try db.deleteSent(vaultId: entry.vaultId, itemId: entry.itemId)
            try accepted.save(db)
            if var newer = try db.outboxEntry(vaultId: entry.vaultId, itemId: entry.itemId) {
                if newer.edits == entry.edits {
                    try db.deleteOutbox(id: newer.id)
                } else {
                    newer.baseRev = envelope.rev // Edited again during the push.
                    try newer.update(db)
                }
            }
            return try db.releaseMoves()
        }
        if hasReleased { requestSync() }
        post(.statusChanged(vault))
        return true
    }

    /// This version was surely not applied. A delete queued meanwhile, in case it had been, may have
    /// nothing left to delete.
    private func forgetSent(_ entry: OutboxRecord, itemId: ItemID, vault: VaultID) throws {
        guard let runtime = runtimes[vault] else { return }
        try cache.write { db in
            try db.deleteSent(vaultId: entry.vaultId, itemId: entry.itemId, blob: entry.blob)
            if let queued = try db.outboxEntry(vaultId: entry.vaultId, itemId: entry.itemId), queued.blob == nil {
                try enqueue((itemId, nil), in: runtime, db: db)
            }
        }
        post(.statusChanged(vault))
    }

    /// Writers seal only under the current key (§8.4): an entry from before a rotation is sealed
    /// again. nil when its key is not here.
    private func reseal(_ entry: OutboxRecord, itemId: ItemID, runtime: VaultRuntime) throws -> OutboxRecord? {
        guard entry.blob != nil, let current = runtime.currentKey, entry.keyVersion != current.keyVersion else { return entry }
        guard let document = ItemCodec.open(entry.version, itemId: itemId, vaultId: runtime.id, keys: runtime.keys) else { return nil }
        var resealed = entry
        resealed.blob = try ItemCodec.seal(
            document, itemId: itemId, cipher: ItemCipher(vaultId: Codec.vaultObjectId(runtime.id), vaultKey: current)
        )
        resealed.keyVersion = current.keyVersion
        try cache.write { try resealed.update($0) }
        return resealed
    }
}
