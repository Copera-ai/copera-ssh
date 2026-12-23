import APIKit
import Foundation
import GRDB
import TermioCore
import VaultCrypto

extension SyncedVaultRepository {
    /// Pulls every change after the vault's cursor (`docs/E2E.md` §8.4). An item under a newer key
    /// than ours stops it there: the member record is fetched once more and its grant opened, and if
    /// that does not help the vault shows "Waiting for new key" with the cursor before the item.
    func pull(_ vault: VaultID) async throws {
        guard let runtime = runtimes[vault], !runtime.removed, runtime.currentKey != nil, !runtime.phase.isBlocked else { return }
        if case .error = runtime.phase, !runtime.hasCurrentKey { return }
        var refreshed = false
        while let cursor = runtimes[vault]?.cursor {
            let page: APIChanges
            do {
                page = try await api.changes(vaultId: vault.rawValue, cursor: cursor, limit: nil)
            } catch let error as APIError where error.code == .notFound || error.code == .forbidden {
                engine.wantsRefresh = true
                return
            }
            switch runtimes[vault]?.phase {
            case .error, .offline: setPhase(vault, .syncing)
            case .synced where page.hasMore: setPhase(vault, .syncing) // Not for the usual page or none: that would only flicker.
            default: break
            }
            if try apply(page, to: vault) {
                if refreshed {
                    setPhase(vault, .waitingForKey)
                    return
                }
                refreshed = true
                try await refreshVaultInfo(vault)
                if runtimes[vault]?.phase.isBlocked != false { return }
            } else if !page.hasMore || (runtimes[vault]?.cursor ?? 0) <= cursor {
                break
            }
        }
        guard let runtime = runtimes[vault] else { return }
        if !runtime.hasCurrentKey {
            setPhase(vault, .waitingForKey) // Rotated, with nothing written since: this device cannot write either.
        } else if runtime.phase == .waitingForKey {
            setPhase(vault, .syncing)
        }
    }

    /// One vault again, with a newer grant when there is one (§6.4, §9.3).
    func refreshVaultInfo(_ vault: VaultID) async throws {
        try await updateVault(api.vault(id: vault.rawValue))
    }

    /// Applies a page at once: items, unsent edits rebased on them, cursor. A stale item is never
    /// applied, and one that does not open is kept apart from the last version that did. Returns
    /// true when one needs a newer grant than this device holds: the cursor stops before it. The
    /// memory follows once the page is stored, so one that could not be is pulled again.
    func apply(_ page: APIChanges, to vault: VaultID) throws -> Bool {
        guard let runtime = runtimes[vault] else { return false }
        var cursor = page.cursor
        var needsNewerGrant = false
        var changed = false
        var hasReleased = false
        try cache.write { db in
            for envelope in page.items {
                switch try apply(envelope, to: runtime, db: db) {
                case .skipped: continue
                case .applied: changed = true
                case .needsNewerGrant:
                    needsNewerGrant = true
                    cursor = envelope.seq - 1
                }
                if needsNewerGrant { break }
            }
            hasReleased = try changed && db.releaseMoves()
            cursor = max(runtime.cursor, cursor)
            var advanced = runtime
            advanced.cursor = cursor
            if cursor > runtime.cursor { try record(of: advanced).save(db) }
        }
        runtimes[vault]?.cursor = cursor
        if hasReleased { requestSync() }
        if changed {
            rebuildSnapshot(vault)
            notifyChange(vault)
            post(.statusChanged(vault))
        } else {
            rebuildIfNeeded(vault)
        }
        return needsNewerGrant
    }

    private enum Applied { case skipped, applied, needsNewerGrant }

    private func apply(_ envelope: APIItemEnvelope, to runtime: VaultRuntime, db: Database) throws -> Applied {
        let vaultId = runtime.info.id
        guard let itemId = ItemID(string: envelope.id) else { return .skipped }
        let known = try db.item(vaultId: vaultId, itemId: envelope.id)
        if let known, known.rev >= envelope.rev { return .skipped }
        var received = ItemRecord(
            vaultId: vaultId, itemId: envelope.id, rev: envelope.rev, seq: envelope.seq, keyVersion: envelope.keyVersion,
            blob: nil, deleted: envelope.deleted
        )
        var remote: ItemCodec.Document?
        if !envelope.deleted {
            // Stale: from a removed member, or a server that went back in time (§8.4).
            guard let readiness = try? KeyVersionPolicy.classifyItem(
                itemKeyVersion: envelope.keyVersion, vaultKeyVersion: runtime.info.keyVersion,
                localMaxKeyVersion: runtime.localMaxKeyVersion
            ) else { return .skipped }
            guard readiness == .openable, runtime.keys[envelope.keyVersion] != nil else { return .needsNewerGrant }
            received.blob = envelope.blob.flatMap { Data(base64URL: $0) } ?? Data()
            remote = ItemCodec.open(received.readable, itemId: itemId, vaultId: runtime.id, keys: runtime.keys)
            if remote == nil {
                received.unreadable = true
                received.readableKeyVersion = known?.readable?.keyVersion
                received.readableBlob = known?.readable?.blob
            }
        }
        if let entry = try db.outboxEntry(vaultId: vaultId, itemId: envelope.id) {
            let source = try wasSent(received, itemId: itemId, runtime: runtime, db: db) ? received : known
            try rebase(entry, on: received, remote: remote, source: source, itemId: itemId, runtime: runtime, db: db)
        }
        try received.save(db)
        // Settled: nothing sent before can still be applied over this version.
        try db.deleteSent(vaultId: vaultId, itemId: envelope.id)
        return .applied
    }

    /// The server has a version this device sent and got no answer about (§8.5).
    private func wasSent(_ received: ItemRecord, itemId: ItemID, runtime: VaultRuntime, db: Database) throws -> Bool {
        guard !received.deleted, !received.unreadable, let version = received.readable else { return false }
        return try db.sent(vaultId: received.vaultId, itemId: received.itemId).contains {
            samePlaintext($0, version, itemId: itemId, runtime: runtime)
        }
    }
}
