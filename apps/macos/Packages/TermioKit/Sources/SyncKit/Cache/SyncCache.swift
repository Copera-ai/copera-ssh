import APIKit
import Foundation
import GRDB

/// The encrypted local cache (`docs/E2E.md` §5.1): server metadata, sealed grants and pins,
/// sealed item envelopes, cursors, `localMaxKeyVersion` and the outbox of sealed local writes.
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
    /// ``deleteFiles(at:)`` once the database is closed.
    public func wipe() throws {
        try writer.write { db in
            for table in ["meta", "vaults", "grants", "items", "outbox", "pins"] {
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
        return migrator
    }
}

// MARK: Records

/// What a sealed outbox entry is waiting for.
enum OutboxState: String, Codable, Sendable {
    case pending
    /// The server answered `403 READ_ONLY`: kept, shown, never retried automatically.
    case readOnly
    /// The vault is gone (removed or left): "You no longer have access to <vault>".
    case noAccess
    /// Rejected for good (e.g. `413 LIMIT_EXCEEDED`).
    case rejected
}

struct VaultRecord: Codable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "vaults"
    var id: String
    var info: Data
    var cursor: Int
    var localMaxKeyVersion: Int
    var removed: Bool
    var position: Int

    func decodedInfo() throws -> APIVault { try JSONDecoder().decode(APIVault.self, from: info) }
}

struct GrantRecord: Codable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "grants"
    var vaultId: String
    var keyVersion: Int
    var grant: Data
}

/// This user's sealed pin about a granter (`docs/E2E-vaults.md` §7.5), as the server returned
/// it. It opens only under the label of `kind`.
struct PinRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "pins"
    var vaultId: String
    var subjectId: String
    var kind: String
    var pin: Data
}

struct ItemRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "items"
    var vaultId: String
    var itemId: String
    var rev: Int
    var seq: Int
    var keyVersion: Int
    var blob: Data?
    var deleted: Bool
}

struct OutboxRecord: Codable, Sendable, Equatable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "outbox"
    var id: Int64?
    var vaultId: String
    var itemId: String
    var baseRev: Int
    var keyVersion: Int
    /// Sealed item (nil for a delete).
    var blob: Data?
    var deleted: Bool
    /// Bumped on every local edit, so a push that raced an edit keeps the newer content.
    var edits: Int
    var state: OutboxState
    var attempts: Int

    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// The account bookkeeping kept for offline unlock: ids and the public/sealed key bundle.
struct AccountMeta: Codable, Sendable, Equatable {
    /// Copera workspace member id.
    var userId: String
    var deviceId: String
    var email: String
    var name: String
    var workspaceId: String
    var workspaceName: String
    var bundle: APIKeyBundle

    /// The member as last seen online (offline launch).
    var session: APISession {
        APISession(
            userId: userId, workspaceId: workspaceId, workspaceName: workspaceName, name: name, email: email,
            hasKeys: true, deviceId: deviceId
        )
    }
}
