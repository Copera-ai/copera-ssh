import APIKit
import Foundation
import TermioCore
import VaultCrypto

extension SyncedVaultRepository {
    /// Pulls `changes` from the vault's cursor until `hasMore` is false (`docs/E2E.md` §8.4,
    /// plan §4.6). An item sealed under a newer key than ours stops the page there: the member
    /// record is re-fetched once and its grant opened; if that does not help, the vault shows
    /// "Waiting for new key" and the cursor stays before the item.
    func pull(_ vault: VaultID) async throws {
        guard let runtime = runtimes[vault], !runtime.removed, runtime.currentKey != nil else { return }
        switch runtime.phase {
        case .waitingForAccess, .granterKeyChanged, .keyRolledBack: return
        case .waitingForKey: break
        default: setPhase(vault, .syncing)
        }
        var refetchedGrant = false
        while true {
            guard let cursor = runtimes[vault]?.cursor else { return }
            let page: APIChanges
            do {
                page = try await api.changes(vaultId: vault.rawValue, cursor: cursor, limit: nil)
            } catch let error as APIError where error.code == .notFound || error.code == .forbidden {
                engine.wantsRefresh = true
                return
            }
            let needsNewerGrant = try apply(page, to: vault)
            if needsNewerGrant {
                if refetchedGrant {
                    setPhase(vault, .waitingForKey)
                    return
                }
                refetchedGrant = true
                try await refreshVaultInfo(vault)
                continue
            }
            if !page.hasMore { break }
        }
        if case .waitingForKey = runtimes[vault]?.phase { setPhase(vault, .syncing) }
    }

    /// `GET /vaults/:id` and opens a newer grant if there is one (§6.4, §9.3).
    func refreshVaultInfo(_ vault: VaultID) async throws {
        let info = try await api.vault(id: vault.rawValue)
        let block = try await grantBlock(for: info)
        guard var runtime = runtimes[vault] else { return }
        runtime.info = info
        acceptCurrentGrant(&runtime, block: block)
        runtimes[vault] = runtime
        persist(vault)
        rebuildSnapshot(vault)
    }

    /// Applies one page atomically (items, rebased outbox entries, cursor). Returns true when an
    /// item needs a newer grant than this device holds.
    func apply(_ page: APIChanges, to vault: VaultID) throws -> Bool { // swiftlint:disable:this cyclomatic_complexity
        guard let runtime = runtimes[vault] else { return false }
        let objectId = try Codec.vaultObjectId(vault)
        var records: [String: ItemRecord] = [:]
        var order: [String] = []
        var outbox: [String: OutboxRecord] = [:]
        var removedOutbox: [Int64] = []
        var cursor = page.cursor
        var needsNewerGrant = false

        for envelope in page.items {
            guard let itemId = ItemID(string: envelope.id) else { continue }
            let cached = try records[envelope.id] ?? cache.item(vaultId: vault.rawValue, itemId: envelope.id)
            if let cached, cached.rev >= envelope.rev { continue }
            var remote: ItemCodec.Document?
            var blob: Data?
            if !envelope.deleted {
                guard let data = envelope.blob.flatMap({ Data(base64URL: $0) }) else { continue }
                let readiness: KeyVersionPolicy.ItemReadiness
                do {
                    readiness = try KeyVersionPolicy.classifyItem(
                        itemKeyVersion: envelope.keyVersion, vaultKeyVersion: runtime.info.keyVersion,
                        localMaxKeyVersion: runtime.localMaxKeyVersion
                    )
                } catch {
                    continue // stale-key-version: a removed member or a rolled-back server (§8.4)
                }
                guard readiness == .openable, let key = runtime.keys[envelope.keyVersion] else {
                    needsNewerGrant = true
                    cursor = max(runtime.cursor, envelope.seq - 1)
                    break
                }
                let cipher = ItemCipher(vaultId: objectId, vaultKey: key)
                guard let document = try? ItemCodec.open(data, itemId: itemId, keyVersion: envelope.keyVersion, cipher: cipher) else {
                    continue // does not authenticate: never applied
                }
                remote = document
                blob = data
            }
            let record = ItemRecord(
                vaultId: vault.rawValue, itemId: envelope.id, rev: envelope.rev, seq: envelope.seq,
                keyVersion: envelope.keyVersion, blob: blob, deleted: envelope.deleted
            )
            if let entry = try outbox[envelope.id] ?? cache.outboxEntry(vaultId: vault.rawValue, itemId: envelope.id),
               entry.state == .pending {
                switch try rebase(entry, base: cached, remote: remote, remoteRev: envelope.rev, runtime: runtime, itemId: itemId) {
                case let .keep(rebased): outbox[envelope.id] = rebased
                case .drop:
                    outbox[envelope.id] = nil
                    if let id = entry.id { removedOutbox.append(id) }
                }
            }
            if records[envelope.id] == nil { order.append(envelope.id) }
            records[envelope.id] = record
        }

        let newCursor = cursor > runtime.cursor ? cursor : nil
        try cache.applyPage(
            vaultId: vault.rawValue, items: order.compactMap { records[$0] }, outbox: Array(outbox.values),
            removedOutbox: removedOutbox, cursor: newCursor
        )
        if let newCursor { runtimes[vault]?.cursor = newCursor }
        if !records.isEmpty {
            rebuildSnapshot(vault)
            notifyChange(vault)
        }
        return needsNewerGrant
    }

    enum Rebase {
        case keep(OutboxRecord)
        case drop
    }

    /// Rebases a pending local write onto a newer server version (per-field merge; the local
    /// edit wins on the same field; a local edit revives a remote delete; a local delete stays a
    /// delete). The result is re-sealed under the current key with the new `baseRev`.
    func rebase( // swiftlint:disable:this function_parameter_count
        _ entry: OutboxRecord, base: ItemRecord?, remote: ItemCodec.Document?, remoteRev: Int,
        runtime: VaultRuntime, itemId: ItemID
    ) throws -> Rebase {
        let objectId = try Codec.vaultObjectId(runtime.id)
        func open(_ blob: Data?, _ keyVersion: Int) -> ItemCodec.Document? {
            guard let blob, let key = runtime.keys[keyVersion] else { return nil }
            return try? ItemCodec.open(blob, itemId: itemId, keyVersion: keyVersion, cipher: ItemCipher(vaultId: objectId, vaultKey: key))
        }
        var rebased = entry
        rebased.baseRev = remoteRev
        rebased.edits += 1
        guard let local = open(entry.blob, entry.keyVersion) else {
            if entry.blob != nil { return .keep(rebased) } // cannot open (key gone): keep as is
            return remote == nil ? .drop : .keep(rebased)
        }
        let merged = remote.map { ItemMerge.merge(base: base?.deleted == false ? open(base?.blob, base?.keyVersion ?? 0) : nil, local: local, remote: $0) }
            ?? local
        if let remote, merged == remote { return .drop }
        guard let key = runtime.currentKey else { return .keep(rebased) }
        rebased.blob = try ItemCodec.seal(merged, itemId: itemId, cipher: ItemCipher(vaultId: objectId, vaultKey: key))
        rebased.keyVersion = key.keyVersion
        return .keep(rebased)
    }
}
