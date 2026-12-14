import APIKit
import Foundation
import GRDB

/// Typed reads and writes. Every call is synchronous (GRDB serializes them), so the sync actor
/// never suspends in the middle of a cache update.
extension SyncCache {
    // MARK: Meta

    func accountMeta() throws -> AccountMeta? {
        try writer.read { db in
            guard let data = try Data.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'account'") else { return nil }
            return try JSONDecoder().decode(AccountMeta.self, from: data)
        }
    }

    func saveAccountMeta(_ meta: AccountMeta) throws {
        let data = try JSONEncoder().encode(meta)
        try writer.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('account', ?)", arguments: [data])
        }
    }

    func metaValue(_ key: String) throws -> Data? {
        try writer.read { db in try Data.fetchOne(db, sql: "SELECT value FROM meta WHERE key = ?", arguments: [key]) }
    }

    func setMetaValue(_ key: String, _ value: Data) throws {
        try writer.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)", arguments: [key, value])
        }
    }

    // MARK: Vaults

    func vaultRecords(includeRemoved: Bool = false) throws -> [VaultRecord] {
        try writer.read { db in
            let request = VaultRecord.order(Column("position"), Column("id"))
            return try (includeRemoved ? request : request.filter(Column("removed") == false)).fetchAll(db)
        }
    }

    func vaultRecord(_ id: String) throws -> VaultRecord? {
        try writer.read { db in try VaultRecord.fetchOne(db, key: id) }
    }

    func saveVault(_ record: VaultRecord) throws {
        try writer.write { db in try record.save(db) }
    }

    /// Deletes a vault and everything cached for it, outbox included.
    func deleteVault(_ id: String) throws {
        try writer.write { db in
            for table in ["vaults"] { try db.execute(sql: "DELETE FROM \(table) WHERE id = ?", arguments: [id]) }
            for table in ["grants", "items", "outbox", "pins"] {
                try db.execute(sql: "DELETE FROM \(table) WHERE vaultId = ?", arguments: [id])
            }
        }
    }

    // MARK: Grants

    func grants(vaultId: String) throws -> [APIVaultGrant] {
        try writer.read { db in
            try GrantRecord.filter(Column("vaultId") == vaultId).order(Column("keyVersion")).fetchAll(db)
        }.compactMap { try? JSONDecoder().decode(APIVaultGrant.self, from: $0.grant) }
    }

    func saveGrant(_ grant: APIVaultGrant, vaultId: String) throws {
        let record = try GrantRecord(vaultId: vaultId, keyVersion: grant.keyVersion, grant: JSONEncoder().encode(grant))
        try writer.write { db in try record.save(db) }
    }

    // MARK: Pins

    func pin(vaultId: String, subjectId: String) throws -> PinRecord? {
        try writer.read { db in try PinRecord.fetchOne(db, key: ["vaultId": vaultId, "subjectId": subjectId]) }
    }

    func savePin(_ record: PinRecord) throws {
        try writer.write { db in try record.save(db) }
    }

    // MARK: Items

    func items(vaultId: String) throws -> [ItemRecord] {
        try writer.read { db in try ItemRecord.filter(Column("vaultId") == vaultId).fetchAll(db) }
    }

    func item(vaultId: String, itemId: String) throws -> ItemRecord? {
        try writer.read { db in
            try ItemRecord.filter(Column("vaultId") == vaultId && Column("itemId") == itemId).fetchOne(db)
        }
    }

    // MARK: Outbox

    /// Entries in creation order.
    func outbox(vaultId: String? = nil, state: OutboxState? = nil) throws -> [OutboxRecord] {
        try writer.read { db in
            var request = OutboxRecord.all()
            if let vaultId { request = request.filter(Column("vaultId") == vaultId) }
            if let state { request = request.filter(Column("state") == state.rawValue) }
            return try request.order(Column("id")).fetchAll(db)
        }
    }

    func outboxEntry(vaultId: String, itemId: String) throws -> OutboxRecord? {
        try writer.read { db in
            try OutboxRecord.filter(Column("vaultId") == vaultId && Column("itemId") == itemId).fetchOne(db)
        }
    }

    func outboxCount(state: OutboxState? = nil) throws -> Int {
        try writer.read { db in
            var request = OutboxRecord.all()
            if let state { request = request.filter(Column("state") == state.rawValue) }
            return try request.fetchCount(db)
        }
    }

    /// Queues a local write. An entry already waiting for the same item is replaced in place
    /// (keeps its position and `baseRev`, bumps `edits`).
    func enqueue(vaultId: String, itemId: String, baseRev: Int, keyVersion: Int, blob: Data?) throws {
        try writer.write { db in
            if var existing = try OutboxRecord.filter(Column("vaultId") == vaultId && Column("itemId") == itemId).fetchOne(db) {
                existing.blob = blob
                existing.deleted = blob == nil
                existing.keyVersion = keyVersion
                existing.edits += 1
                existing.state = .pending
                try existing.update(db)
            } else {
                var record = OutboxRecord(
                    id: nil, vaultId: vaultId, itemId: itemId, baseRev: baseRev, keyVersion: keyVersion,
                    blob: blob, deleted: blob == nil, edits: 1, state: .pending, attempts: 0
                )
                try record.insert(db)
            }
        }
    }

    func updateOutbox(_ record: OutboxRecord) throws {
        try writer.write { db in try record.update(db) }
    }

    func deleteOutbox(id: Int64) throws {
        try writer.write { db in _ = try OutboxRecord.deleteOne(db, key: id) }
    }

    func setOutboxState(vaultId: String, _ state: OutboxState) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE outbox SET state = ? WHERE vaultId = ?", arguments: [state.rawValue, vaultId])
        }
    }

    /// Applies one pulled page atomically: item rows, rebased outbox entries and the cursor.
    func applyPage(vaultId: String, items: [ItemRecord], outbox: [OutboxRecord], removedOutbox: [Int64], cursor: Int?) throws {
        try writer.write { db in
            for item in items { try item.save(db) }
            for var entry in outbox {
                if entry.id == nil { try entry.insert(db) } else { try entry.update(db) }
            }
            for id in removedOutbox { _ = try OutboxRecord.deleteOne(db, key: id) }
            if let cursor {
                try db.execute(sql: "UPDATE vaults SET cursor = ? WHERE id = ?", arguments: [cursor, vaultId])
            }
        }
    }

    /// Records a successful push: the server's envelope replaces the cached one; the outbox
    /// entry is removed, or rebased when the user edited the item again in the meantime.
    func completePush(entry: OutboxRecord, envelope: ItemRecord, editedMeanwhile: OutboxRecord?) throws {
        try writer.write { db in
            try envelope.save(db)
            if var newer = editedMeanwhile {
                newer.baseRev = envelope.rev
                newer.attempts = 0
                try newer.update(db)
            } else if let id = entry.id {
                _ = try OutboxRecord.deleteOne(db, key: id)
            }
        }
    }
}
