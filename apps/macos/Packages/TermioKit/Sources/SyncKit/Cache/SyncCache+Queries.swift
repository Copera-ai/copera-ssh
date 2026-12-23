import APIKit
import Foundation
import GRDB

/// Every call is synchronous (GRDB serializes them), so the sync actor never suspends in the
/// middle of a cache update. The queries are on `Database`, so several of them make one transaction.
extension SyncCache {
    func read<T>(_ work: (Database) throws -> T) throws -> T { try writer.read(work) }

    /// All or nothing.
    func write<T>(_ work: (Database) throws -> T) throws -> T { try writer.write(work) }

    // MARK: Meta

    func accountMeta() throws -> AccountMeta? { try read { try $0.accountMeta() } }
    func saveAccountMeta(_ meta: AccountMeta) throws { try write { try $0.saveAccountMeta(meta) } }

    /// A sign-in started, and it is not known yet whether it belongs to the member of this cache.
    func isSignInUnchecked() throws -> Bool { try metaValue(Database.uncheckedSignInKey) != nil }
    func setSignInUnchecked(_ value: Bool) throws {
        if value { try setMetaValue(Database.uncheckedSignInKey, Data([1])) } else {
            try write { try $0.execute(sql: "DELETE FROM meta WHERE key = ?", arguments: [Database.uncheckedSignInKey]) }
        }
    }

    func metaValue(_ key: String) throws -> Data? { try read { try $0.metaValue(key) } }
    func setMetaValue(_ key: String, _ value: Data) throws { try write { try $0.setMetaValue(key, value) } }

    // MARK: Vaults and items

    func vaultRecords() throws -> [VaultRecord] {
        try read { try VaultRecord.order(Column("position"), Column("id")).fetchAll($0) }
    }

    func saveVault(_ record: VaultRecord) throws { try write { try record.save($0) } }
    func items(vaultId: String) throws -> [ItemRecord] { try read { try $0.items(vaultId: vaultId) } }
    func item(vaultId: String, itemId: String) throws -> ItemRecord? { try read { try $0.item(vaultId: vaultId, itemId: itemId) } }

    // MARK: Outbox

    /// Entries in creation order.
    func outbox(vaultId: String? = nil) throws -> [OutboxRecord] { try read { try $0.outbox(vaultId: vaultId) } }

    func outboxEntry(vaultId: String, itemId: String) throws -> OutboxRecord? {
        try read { try $0.outboxEntry(vaultId: vaultId, itemId: itemId) }
    }

    /// Every change the server does not have: waiting, refused or kept.
    func unsentCount() throws -> Int { try read { try $0.unsentCount() } }
}

extension Database {
    // MARK: Meta

    private static let accountKey = "account"
    private static let recoveryKey = "recoveryKey"
    fileprivate static let uncheckedSignInKey = "signInUnchecked"
    /// Deletes are queued that may belong to a move nobody stored.
    static let unlinkedMovesKey = "unlinkedMoves"

    func metaValue(_ key: String) throws -> Data? {
        try Data.fetchOne(self, sql: "SELECT value FROM meta WHERE key = ?", arguments: [key])
    }

    func setMetaValue(_ key: String, _ value: Data) throws {
        try execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)", arguments: [key, value])
    }

    func accountMeta() throws -> AccountMeta? {
        try metaValue(Self.accountKey).map { try JSONDecoder().decode(AccountMeta.self, from: $0) }
    }

    func saveAccountMeta(_ meta: AccountMeta) throws { try setMetaValue(Self.accountKey, JSONEncoder().encode(meta)) }

    func recoveryChange() throws -> RecoveryChange? {
        try metaValue(Self.recoveryKey).map { try JSONDecoder().decode(RecoveryChange.self, from: $0) }
    }

    /// nil forgets it.
    func saveRecoveryChange(_ change: RecoveryChange?) throws {
        if let change {
            try setMetaValue(Self.recoveryKey, JSONEncoder().encode(change))
        } else {
            try execute(sql: "DELETE FROM meta WHERE key = ?", arguments: [Self.recoveryKey])
        }
    }

    // MARK: Vaults

    /// Deletes a vault with what is kept for it, unsent changes included. The pins and the highest
    /// key version belong to the vault id and stay for when it is listed again (§6.4, §7.5): only
    /// ``SyncCache/wipe()`` deletes them.
    func deleteVault(_ id: String) throws {
        try execute(sql: "DELETE FROM vaults WHERE id = ?", arguments: [id])
        for table in ["grants", "items", "outbox", "kept", "sent", "moves"] { try deleteAll(from: table, vaultId: id) }
    }

    /// This user lost the vault: its items go, and its unsent changes are kept with the versions
    /// they were made on. False when there are none, and then nothing of the vault is left.
    func closeVault(_ record: VaultRecord) throws -> Bool {
        for entry in try outbox(vaultId: record.id) {
            let base = try entry.isBehind ? entry.base : item(vaultId: record.id, itemId: entry.itemId)?.readable
            var kept = KeptRecord(
                id: nil, vaultId: record.id, itemId: entry.itemId, keyVersion: entry.keyVersion, blob: entry.blob,
                baseKeyVersion: base?.keyVersion, baseBlob: base?.blob
            )
            try kept.insert(self)
        }
        guard try !kept(vaultId: record.id).isEmpty else {
            try deleteVault(record.id)
            return false
        }
        for table in ["items", "outbox", "sent"] { try deleteAll(from: table, vaultId: record.id) }
        try record.save(self)
        return true
    }

    private func deleteAll(from table: String, vaultId: String) throws {
        try execute(sql: "DELETE FROM \(table) WHERE vaultId = ?", arguments: [vaultId])
    }

    // MARK: Grants and pins

    /// The newest grant this device ever opened for this vault id (§6.4); 0 for none.
    func highestKeyVersion(vaultId: String) throws -> Int {
        try Int.fetchOne(self, sql: "SELECT highest FROM keyVersions WHERE vaultId = ?", arguments: [vaultId]) ?? 0
    }

    /// Every key version this device ever opened, oldest first.
    func grants(vaultId: String) throws -> [GrantRecord] {
        try GrantRecord.filter(Column("vaultId") == vaultId).order(Column("keyVersion")).fetchAll(self)
    }

    /// An accepted grant, which raises the highest key version.
    func saveGrant(_ record: GrantRecord) throws {
        try record.save(self)
        try execute(sql: """
            INSERT INTO keyVersions (vaultId, highest) VALUES (?, ?)
            ON CONFLICT (vaultId) DO UPDATE SET highest = MAX(highest, excluded.highest)
            """, arguments: [record.vaultId, record.keyVersion])
    }

    func pin(vaultId: String, subjectId: String) throws -> PinRecord? {
        try PinRecord.fetchOne(self, key: ["vaultId": vaultId, "subjectId": subjectId])
    }

    func deletePin(vaultId: String, subjectId: String) throws {
        _ = try PinRecord.deleteOne(self, key: ["vaultId": vaultId, "subjectId": subjectId])
    }

    // MARK: Items

    func items(vaultId: String) throws -> [ItemRecord] {
        try ItemRecord.filter(Column("vaultId") == vaultId).order(Column("itemId")).fetchAll(self)
    }

    func item(vaultId: String, itemId: String) throws -> ItemRecord? {
        try ItemRecord.filter(Column("vaultId") == vaultId && Column("itemId") == itemId).fetchOne(self)
    }

    /// Those with a change waiting are left out: the change says what becomes of them.
    func unreadableItems(vaultId: String) throws -> [ItemRecord] {
        try ItemRecord.fetchAll(self, sql: """
            SELECT * FROM items WHERE vaultId = :vaultId AND unreadable
                AND itemId NOT IN (SELECT itemId FROM outbox WHERE vaultId = :vaultId) ORDER BY itemId
            """, arguments: ["vaultId": vaultId])
    }

    // MARK: Outbox

    func outbox(vaultId: String? = nil) throws -> [OutboxRecord] {
        let entries = OutboxRecord.order(Column("id"))
        return try (vaultId.map { entries.filter(Column("vaultId") == $0) } ?? entries).fetchAll(self)
    }

    func outboxEntry(vaultId: String, itemId: String) throws -> OutboxRecord? {
        try OutboxRecord.filter(Column("vaultId") == vaultId && Column("itemId") == itemId).fetchOne(self)
    }

    /// The oldest pending entry created after `id`. The delete of a moved item waits for its move.
    func nextPending(after id: Int64) throws -> OutboxRecord? {
        try OutboxRecord.fetchOne(self, sql: """
            SELECT * FROM outbox WHERE state = ? AND id > ? AND (blob IS NOT NULL OR NOT EXISTS (
                SELECT 1 FROM moves WHERE moves.vaultId = outbox.vaultId AND moves.itemId = outbox.itemId AND isRemoved
                UNION SELECT 1 FROM meta WHERE key = ?))
            ORDER BY id LIMIT 1
            """, arguments: [OutboxState.pending.rawValue, id, Self.unlinkedMovesKey])
    }

    /// Queues a local write. An entry already there for the item is replaced in place: it keeps its
    /// position and its `baseRev`, which every pull moves, and bumps `edits`.
    func enqueue( // swiftlint:disable:this function_parameter_count
        vaultId: String, itemId: String, baseRev: Int, keyVersion: Int, blob: Data?, state: OutboxState, yields: Bool = false
    ) throws {
        if var existing = try outboxEntry(vaultId: vaultId, itemId: itemId) {
            existing.blob = blob
            existing.deleted = blob == nil
            existing.keyVersion = keyVersion
            existing.edits += 1
            existing.state = state
            existing.yields = yields
            existing.bringUpToDate()
            try existing.update(self)
        } else {
            var record = OutboxRecord(
                id: nil, vaultId: vaultId, itemId: itemId, baseRev: baseRev, keyVersion: keyVersion,
                blob: blob, deleted: blob == nil, edits: 1, state: state, attempts: 0, yields: yields
            )
            try record.insert(self)
        }
    }

    /// Only the content that was meant: an edit made since goes its own way.
    func setOutboxState(_ entry: OutboxRecord, _ state: OutboxState) throws {
        try execute(
            sql: "UPDATE outbox SET state = ? WHERE id = ? AND edits = ?", arguments: [state.rawValue, entry.id, entry.edits]
        )
    }

    func deleteOutbox(id: Int64?) throws { try execute(sql: "DELETE FROM outbox WHERE id = ?", arguments: [id]) }

    /// Every change the server does not have: waiting, refused or kept.
    func unsentCount(vaultId: String? = nil) throws -> Int {
        try Int.fetchOne(self, sql: """
            SELECT (SELECT COUNT(*) FROM outbox WHERE :vaultId IS NULL OR vaultId = :vaultId)
                + (SELECT COUNT(*) FROM kept WHERE :vaultId IS NULL OR vaultId = :vaultId)
            """, arguments: ["vaultId": vaultId]) ?? 0
    }

    /// Those that are not sent by themselves.
    func refusedCount(vaultId: String) throws -> Int {
        try Int.fetchOne(self, sql: """
            SELECT (SELECT COUNT(*) FROM outbox WHERE vaultId = :vaultId AND state <> 'pending')
                + (SELECT COUNT(*) FROM kept WHERE vaultId = :vaultId)
            """, arguments: ["vaultId": vaultId]) ?? 0
    }

    // MARK: Kept changes

    /// In creation order.
    func kept(vaultId: String) throws -> [KeptRecord] {
        try KeptRecord.filter(Column("vaultId") == vaultId).order(Column("id")).fetchAll(self)
    }

    func deleteKept(id: Int64?) throws { try execute(sql: "DELETE FROM kept WHERE id = ?", arguments: [id]) }

    // MARK: Sent versions

    /// Before a version goes out: until an answer or a pull settles it, the server may have it
    /// (§8.5). False when the same version went out before.
    func addSent(vaultId: String, itemId: String, version: SealedVersion) throws -> Bool {
        try execute(
            sql: "INSERT OR IGNORE INTO sent (vaultId, itemId, keyVersion, blob) VALUES (?, ?, ?, ?)",
            arguments: [vaultId, itemId, version.keyVersion, version.blob]
        )
        return changesCount > 0
    }

    func sent(vaultId: String, itemId: String) throws -> [SealedVersion] {
        try Row.fetchAll(
            self, sql: "SELECT keyVersion, blob FROM sent WHERE vaultId = ? AND itemId = ?", arguments: [vaultId, itemId]
        ).map { SealedVersion(keyVersion: $0["keyVersion"], blob: $0["blob"]) }
    }

    /// One version, or every one of the item.
    func deleteSent(vaultId: String, itemId: String, blob: Data? = nil) throws {
        try execute(
            sql: "DELETE FROM sent WHERE vaultId = :vaultId AND itemId = :itemId AND (:blob IS NULL OR blob = :blob)",
            arguments: ["vaultId": vaultId, "itemId": itemId, "blob": blob]
        )
    }
}
