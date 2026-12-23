import APIKit
import Foundation
import GRDB

/// The encrypted local cache (`docs/E2E.md` §5.1): server metadata, sealed grants and pins,
/// sealed item envelopes, cursors, `localMaxKeyVersion`, the outbox of sealed local writes and
/// the changes kept from a vault this user lost.
/// **No plaintext is ever written here.** Migrations are append-only: never edit a registered one.
public final class SyncCache: Sendable {
    public let writer: any DatabaseWriter
    /// The database file, nil for an in-memory cache.
    public let fileURL: URL?

    /// The synced cache's file name.
    public static let syncFileName = "sync.sqlite"
    /// The local-only vaults' file name (``LocalVaultRepository``).
    public static let localFileName = "local.sqlite"

    /// Opens (or creates) `fileName` in `directory`. The directory is created `0700`, the
    /// database files are `0600`.
    public convenience init(directory: URL, fileName: String = SyncCache.syncFileName) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let url = directory.appending(path: fileName)
        var config = Configuration()
        config.busyMode = .timeout(5)
        let queue = try DatabaseQueue(path: url.path, configuration: config)
        try self.init(writer: queue, fileURL: url)
        try restrictPermissions()
    }

    /// In-memory cache (tests, previews).
    public convenience init() throws {
        try self.init(writer: DatabaseQueue(), fileURL: nil)
    }

    init(writer: any DatabaseWriter, fileURL: URL?) throws {
        self.writer = writer
        self.fileURL = fileURL
        try Self.migrator.migrate(writer)
    }

    /// `~/Library/Application Support/<bundle id>/`.
    public static func defaultDirectory(bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "ai.copera.ssh") -> URL {
        URL.applicationSupportDirectory.appending(path: bundleIdentifier, directoryHint: .isDirectory)
    }

    /// Sets `0600` on the database and its journal files (they may appear later; call again
    /// after writes if needed).
    public func restrictPermissions() throws {
        guard let fileURL else { return }
        for suffix in ["", "-wal", "-shm", "-journal"] {
            let path = fileURL.path + suffix
            if FileManager.default.fileExists(atPath: path) {
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            }
        }
    }

    /// Sign-out (§5.5): empties every table. The caller deletes the files afterwards with
    /// ``deleteFiles(in:fileName:)`` once the database is closed.
    public func wipe() throws {
        try writer.write { db in
            for table in ["meta", "vaults", "keyVersions", "grants", "items", "outbox", "pins", "kept", "sent", "moves"] {
                try db.execute(sql: "DELETE FROM \(table)")
            }
        }
    }

    /// Deletes the database and its journal files in `directory`.
    public static func deleteFiles(in directory: URL, fileName: String = SyncCache.syncFileName) {
        let url = directory.appending(path: fileName)
        for suffix in ["", "-wal", "-shm", "-journal"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "meta") { table in
                table.column("key", .text).primaryKey()
                table.column("value", .blob).notNull()
            }
            try db.create(table: "vaults") { table in
                table.column("id", .text).primaryKey()
                // The server's `Vault` JSON with this user's member record (grant and pins are
                // sealed; names and emails are server-visible metadata, §1).
                table.column("info", .blob).notNull()
                table.column("cursor", .integer).notNull().defaults(to: 0)
                table.column("localMaxKeyVersion", .integer).notNull().defaults(to: 0)
                table.column("removed", .boolean).notNull().defaults(to: false)
                table.column("position", .integer).notNull().defaults(to: 0)
            }
            try db.create(table: "grants") { table in
                table.column("vaultId", .text).notNull()
                table.column("keyVersion", .integer).notNull()
                table.column("grant", .blob).notNull()
                table.primaryKey(["vaultId", "keyVersion"])
            }
            try db.create(table: "items") { table in
                table.column("vaultId", .text).notNull()
                table.column("itemId", .text).notNull()
                table.column("rev", .integer).notNull()
                table.column("seq", .integer).notNull()
                table.column("keyVersion", .integer).notNull()
                table.column("blob", .blob)
                table.column("deleted", .boolean).notNull()
                table.primaryKey(["vaultId", "itemId"])
            }
            try db.create(table: "outbox") { table in
                table.autoIncrementedPrimaryKey("id")
                table.column("vaultId", .text).notNull()
                table.column("itemId", .text).notNull()
                table.column("baseRev", .integer).notNull()
                table.column("keyVersion", .integer).notNull()
                table.column("blob", .blob)
                table.column("deleted", .boolean).notNull()
                table.column("edits", .integer).notNull().defaults(to: 1)
                table.column("state", .text).notNull().defaults(to: OutboxState.pending.rawValue)
                table.column("attempts", .integer).notNull().defaults(to: 0)
                table.uniqueKey(["vaultId", "itemId"])
            }
        }
        // P6 sharing model: the cached `Vault` shape changed (access principals, member state,
        // per-member pins) and v1 shares cannot be opened any more. Cached vaults are dropped
        // (the next sync refetches them) and a table for the granter pins this device opened
        // grants with is added, so cached grants still open offline.
        migrator.registerMigration("v2") { db in
            for table in ["vaults", "grants", "items", "outbox"] {
                try db.execute(sql: "DELETE FROM \(table)")
            }
            try db.create(table: "pins") { table in
                table.column("vaultId", .text).notNull()
                table.column("subjectId", .text).notNull()
                table.column("kind", .text).notNull()
                table.column("pin", .blob).notNull()
                table.primaryKey(["vaultId", "subjectId"])
            }
        }
        migrator.registerMigration("v3", migrate: migrateToV3)
        return migrator
    }

    /// The highest key version and the pins outlive the vault (§6.4, §7.5); each grant keeps the pin
    /// it opened with; unreadable items (§8.4), kept changes (§9.3), writes without an answer (§8.5)
    /// and moves the server does not have whole (`docs/E2E.md` §10) are stored. Every vault is read once more from the start: rows already cached stay as
    /// they are, and items that were left out because they do not open are found.
    @Sendable private static func migrateToV3(_ db: Database) throws {
        try db.create(table: "keyVersions") { table in
            table.column("vaultId", .text).primaryKey()
            table.column("highest", .integer).notNull()
        }
        try db.execute(sql: "INSERT INTO keyVersions (vaultId, highest) SELECT id, localMaxKeyVersion FROM vaults")
        try db.execute(sql: "UPDATE vaults SET cursor = 0")
        try db.alter(table: "grants") { table in
            table.add(column: "pinKind", .text)
            table.add(column: "pin", .blob)
        }
        try db.alter(table: "items") { table in
            table.add(column: "unreadable", .boolean).notNull().defaults(to: false)
            table.add(column: "readableKeyVersion", .integer)
            table.add(column: "readableBlob", .blob)
        }
        try db.alter(table: "outbox") { table in
            table.add(column: "isBehind", .boolean).notNull().defaults(to: false)
            table.add(column: "behindKeyVersion", .integer)
            table.add(column: "behindBlob", .blob)
            table.add(column: "yields", .boolean).notNull().defaults(to: false)
        }
        try db.create(table: "kept") { table in
            table.autoIncrementedPrimaryKey("id")
            table.column("vaultId", .text).notNull()
            table.column("itemId", .text).notNull()
            table.column("keyVersion", .integer).notNull()
            table.column("blob", .blob)
            table.column("baseKeyVersion", .integer)
            table.column("baseBlob", .blob)
        }
        // The last case has lost the version it was made on, and the server has a newer one: only a
        // person can say which of the two stays.
        let lost = """
            state = 'noAccess' OR vaultId IN (SELECT id FROM vaults WHERE removed)
                OR EXISTS (SELECT 1 FROM items WHERE items.vaultId = outbox.vaultId
                    AND items.itemId = outbox.itemId AND items.rev > outbox.baseRev)
            """
        try db.execute(sql: """
            INSERT INTO kept (vaultId, itemId, keyVersion, blob)
            SELECT vaultId, itemId, keyVersion, blob FROM outbox WHERE \(lost) ORDER BY id
            """)
        try db.execute(sql: "DELETE FROM outbox WHERE \(lost)")
        for (table, column) in [("grants", "vaultId"), ("vaults", "id")] {
            try db.execute(sql: """
                DELETE FROM \(table) WHERE \(column) IN (SELECT id FROM vaults WHERE removed)
                    AND \(column) NOT IN (SELECT vaultId FROM kept)
                """)
        }
        try db.execute(sql: "UPDATE outbox SET state = 'invalid' WHERE state = 'rejected'")
        try db.create(table: "sent") { table in
            table.column("vaultId", .text).notNull()
            table.column("itemId", .text).notNull()
            table.column("keyVersion", .integer).notNull()
            table.column("blob", .blob).notNull()
            table.uniqueKey(["vaultId", "itemId", "blob"])
        }
        try db.create(table: "moves") { table in
            table.column("moveId", .integer).notNull().indexed()
            table.column("vaultId", .text).notNull()
            table.column("itemId", .text).notNull()
            table.column("destinationVaultId", .text).notNull()
            table.column("destinationItemId", .text).notNull()
            table.column("isRemoved", .boolean).notNull()
            table.column("keyVersion", .integer)
            table.column("blob", .blob)
            table.column("baseKeyVersion", .integer)
            table.column("baseBlob", .blob)
        }
        try db.execute(sql: """
            INSERT INTO meta (key, value) SELECT ?, x'01' WHERE EXISTS (SELECT 1 FROM outbox WHERE blob IS NULL)
            """, arguments: [Database.unlinkedMovesKey])
        try db.create(index: "movesOnSource", on: "moves", columns: ["vaultId", "itemId"])
        try db.create(index: "movesOnDestination", on: "moves", columns: ["destinationVaultId", "destinationItemId"])
    }
}
