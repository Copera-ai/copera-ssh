import APIKit
import Foundation
import GRDB
import VaultCrypto

/// Why a sealed outbox entry waits. Everything but ``pending`` is kept and shown, and only a person
/// sends it again (`docs/E2E-vaults.md` §9.3).
enum OutboxState: String, Codable, Sendable {
    case pending
    /// This user may only view the vault.
    case readOnly
    /// The vault is full.
    case limitExceeded
    /// The server does not accept it.
    case invalid
    case tooLarge
    /// It would replace a version this app cannot read, which only a person may decide (§8.4).
    case unreadable
}

/// A sealed item and the key that opens it.
struct SealedVersion: Sendable, Equatable {
    var keyVersion: Int
    var blob: Data
}

struct VaultRecord: Codable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "vaults"
    var id: String
    var info: Data
    /// Everything up to here was pulled.
    var cursor: Int
    /// Also kept in `keyVersions`, which outlives this row (§6.4).
    var localMaxKeyVersion: Int
    /// Only its kept changes are left.
    var removed: Bool
    var position: Int

    func decodedInfo() throws -> APIVault { try JSONDecoder().decode(APIVault.self, from: info) }
}

/// A grant this device opened, with the granter's pin it opened with (none for a self-grant).
struct GrantRecord: Codable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "grants"
    var vaultId: String
    var keyVersion: Int
    var grant: Data
    var pinKind: String?
    var pin: Data?

    init(_ grant: APIVaultGrant, vaultId: String, pin: PinRecord?) throws {
        self.vaultId = vaultId
        keyVersion = grant.keyVersion
        self.grant = try JSONEncoder().encode(grant)
        pinKind = pin?.kind
        self.pin = pin?.pin
    }

    func decodedGrant() throws -> APIVaultGrant { try JSONDecoder().decode(APIVaultGrant.self, from: grant) }
}

/// This user's sealed pin about a member (`docs/E2E-vaults.md` §7.5), as this device remembers it.
/// It opens only under the label of `kind`.
struct PinRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "pins"
    var vaultId: String
    var subjectId: String
    var kind: String
    var pin: Data
}

/// An item as the server has it.
struct ItemRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "items"
    var vaultId: String
    var itemId: String
    var rev: Int
    var seq: Int
    var keyVersion: Int
    /// nil for a tombstone.
    var blob: Data?
    var deleted: Bool
    /// The blob does not open, or is not an item (§8.4): kept as it came.
    var unreadable = false
    /// For an unreadable item: the version before it that opened.
    var readableKeyVersion: Int?
    var readableBlob: Data?

    /// What can be shown of it, and what later versions are compared with.
    var readable: SealedVersion? {
        if unreadable {
            guard let readableKeyVersion, let readableBlob else { return nil }
            return SealedVersion(keyVersion: readableKeyVersion, blob: readableBlob)
        }
        return deleted ? nil : blob.map { SealedVersion(keyVersion: keyVersion, blob: $0) }
    }
}

/// A sealed local write the server has not accepted.
struct OutboxRecord: Codable, Sendable, Equatable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "outbox"
    var id: Int64?
    var vaultId: String
    var itemId: String
    /// The server version it builds on; 0 creates.
    var baseRev: Int
    var keyVersion: Int
    /// Sealed item (nil for a delete).
    var blob: Data?
    var deleted: Bool
    /// Bumped on every local edit, so a push that raced an edit keeps the newer content.
    var edits: Int
    var state: OutboxState
    var attempts: Int
    /// The content is not merged with the version of `baseRev`, because it did not fit or a key is
    /// missing. It is not sent like that: it would undo what others wrote.
    var isBehind = false
    /// When it is behind: the version it was made on, if there was one.
    var behindKeyVersion: Int?
    var behindBlob: Data?
    /// It came from outside the account: it is dropped, and never merged, when someone else wrote the
    /// item meanwhile. An edit of the item in this app is a change like any other again.
    var yields = false

    var version: SealedVersion? { blob.map { SealedVersion(keyVersion: keyVersion, blob: $0) } }

    /// The version it was made on, when it is behind.
    var base: SealedVersion? {
        guard let behindKeyVersion, let behindBlob else { return nil }
        return SealedVersion(keyVersion: behindKeyVersion, blob: behindBlob)
    }

    /// Marks it as made on `base`, and not merged with what came after.
    mutating func putBehind(_ base: SealedVersion?) {
        isBehind = true
        (behindKeyVersion, behindBlob) = (base?.keyVersion, base?.blob)
    }

    mutating func bringUpToDate() {
        isBehind = false
        (behindKeyVersion, behindBlob) = (nil, nil)
    }

    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// One item of a move that the server does not have whole at its destination yet
/// (`docs/E2E.md` §10).
struct MoveRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "moves"
    /// The same for all its items.
    var moveId: Int64
    var vaultId: String
    var itemId: String
    var destinationVaultId: String
    var destinationItemId: String
    /// To be deleted at the source; false for a key that was only copied along.
    var isRemoved: Bool
    /// A change of the item that had not been sent: it comes back if the move stops.
    var keyVersion: Int?
    var blob: Data?
    /// The version that change was made on.
    var baseKeyVersion: Int?
    var baseBlob: Data?

    var edit: SealedVersion? { keyVersion.flatMap { version in blob.map { SealedVersion(keyVersion: version, blob: $0) } } }
    var base: SealedVersion? { baseKeyVersion.flatMap { version in baseBlob.map { SealedVersion(keyVersion: version, blob: $0) } } }
}

/// A change from before this user lost the vault (§9.3). It outlives the vault coming back, and
/// waits for a person. Two memberships may have left a change each for one item.
struct KeptRecord: Codable, Sendable, Equatable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "kept"
    var id: Int64?
    var vaultId: String
    var itemId: String
    var keyVersion: Int
    /// The change (nil for a delete).
    var blob: Data?
    /// The server version it was made on, when there was one.
    var baseKeyVersion: Int?
    var baseBlob: Data?

    var version: SealedVersion? { blob.map { SealedVersion(keyVersion: keyVersion, blob: $0) } }
    var base: SealedVersion? {
        guard let baseKeyVersion, let baseBlob else { return nil }
        return SealedVersion(keyVersion: baseKeyVersion, blob: baseBlob)
    }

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

/// A new recovery key whose upload is not settled, or how it ended (`docs/E2E.md` §5.4). Wraps
/// only, never the key.
struct RecoveryChange: Codable, Sendable, Equatable {
    var sent: String
    var previous: String
    var notice: RecoveryKeyNotice
}
