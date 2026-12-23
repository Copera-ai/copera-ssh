import APIKit
import Foundation
import VaultCrypto

// Items (`docs/api.md`).
extension FakeServer {
    // MARK: Items

    private func writableVault(_ id: String, _ caller: Caller) throws -> Vault {
        let vault = try activeVault(id, caller)
        guard vault.member(caller.userId)?.role.canWrite == true else { throw Self.fail(403, .readOnly) }
        if let writeRefusal, refusedVault == nil || refusedVault == id {
            guard acceptedBeforeRefusal > 0 else { throw writeRefusal }
            acceptedBeforeRefusal -= 1
        }
        return vault
    }

    static func isItemId(_ id: String) -> Bool { id.utf8.count == 22 && Data(base64URL: id)?.count == 16 }

    /// Items with `seq > cursor`, ascending; a page never splits a `seq`.
    func changes(_ caller: Caller, vaultId: String, cursor: Int, limit: Int?) throws -> APIChanges {
        let vault = try activeVault(vaultId, caller)
        let pending = vault.items.values.filter { $0.seq > cursor }.sorted { ($0.seq, $0.id) < ($1.seq, $1.id) }
        let limit = max(1, limit ?? pageLimit)
        var page: [APIItemEnvelope] = []
        for item in pending {
            if page.count >= limit, item.seq != page.last?.seq { break }
            page.append(item)
        }
        let hasMore = page.count < pending.count
        return APIChanges(items: page, cursor: page.last?.seq ?? max(cursor, vault.changeSeq), hasMore: hasMore)
    }

    func putItem(_ caller: Caller, vaultId: String, itemId: String, _ body: APIPutItemRequest) throws -> APIItemEnvelope {
        var vault = try writableVault(vaultId, caller)
        guard Self.isItemId(itemId) else { throw Self.fail(400, .validationError) }
        try Self.validateBlob(body.blob)
        guard body.keyVersion == vault.keyVersion else { throw Self.fail(409, .keyVersionMismatch, keyVersion: vault.keyVersion) }
        let current = vault.items[itemId]?.rev ?? 0
        guard body.baseRev == current else {
            versionConflicts += 1
            throw Self.fail(409, .versionConflict, rev: current)
        }
        vault.changeSeq += 1
        let envelope = APIItemEnvelope(
            id: itemId, vaultId: vaultId, rev: current + 1, seq: vault.changeSeq, keyVersion: body.keyVersion,
            blob: body.blob, deleted: false, updatedAt: Self.date
        )
        vault.items[itemId] = envelope
        vaults[vaultId] = vault
        writeLog.append(WriteRecord(vaultId: vaultId, itemId: itemId, deleted: false))
        emitVault(vault)
        guard echoesJunk else { return envelope }
        var echo = envelope
        echo.blob = Self.unopenableBlob()
        return echo
    }

    func deleteItem(_ caller: Caller, vaultId: String, itemId: String, baseRev: Int) throws -> APIItemEnvelope {
        var vault = try writableVault(vaultId, caller)
        // `baseRev` 0 of an id the server never saw leaves a tombstone (`docs/api.md`).
        let current = vault.items[itemId]
        let rev = current?.rev ?? 0
        guard baseRev == rev else {
            versionConflicts += 1
            throw Self.fail(409, .versionConflict, rev: rev)
        }
        if let current, current.deleted { return current }
        vault.changeSeq += 1
        let envelope = APIItemEnvelope(
            id: itemId, vaultId: vaultId, rev: rev + 1, seq: vault.changeSeq, keyVersion: current?.keyVersion ?? vault.keyVersion,
            blob: nil, deleted: true, updatedAt: Self.date
        )
        vault.items[itemId] = envelope
        vaults[vaultId] = vault
        writeLog.append(WriteRecord(vaultId: vaultId, itemId: itemId, deleted: true))
        emitVault(vault)
        return envelope
    }

    func batch(_ caller: Caller, vaultId: String, _ body: APIBatchRequest) throws -> APIBatchResponse {
        var vault = try writableVault(vaultId, caller)
        guard body.keyVersion == vault.keyVersion else { throw Self.fail(409, .keyVersionMismatch, keyVersion: vault.keyVersion) }
        guard Set(body.ops.map(\.id)).count == body.ops.count, body.ops.allSatisfy({ Self.isItemId($0.id) }) else {
            throw Self.fail(400, .validationError)
        }
        let conflicts = body.ops.compactMap { op -> APIRevConflict? in
            let rev = vault.items[op.id]?.rev ?? 0
            return rev == op.baseRev ? nil : APIRevConflict(id: op.id, rev: rev)
        }
        guard conflicts.isEmpty else { throw Self.fail(409, .versionConflict, conflicts: conflicts) }
        for op in body.ops where !op.deleted { try Self.validateBlob(op.blob ?? "") }
        vault.changeSeq += 1
        var written: [APIItemEnvelope] = []
        for op in body.ops {
            let envelope = APIItemEnvelope(
                id: op.id, vaultId: vaultId, rev: op.baseRev + 1, seq: vault.changeSeq, keyVersion: body.keyVersion,
                blob: op.deleted ? nil : op.blob, deleted: op.deleted, updatedAt: Self.date
            )
            vault.items[op.id] = envelope
            written.append(envelope)
            writeLog.append(WriteRecord(vaultId: vaultId, itemId: op.id, deleted: op.deleted))
        }
        vaults[vaultId] = vault
        emitVault(vault)
        return APIBatchResponse(changeSeq: vault.changeSeq, items: written)
    }
}
