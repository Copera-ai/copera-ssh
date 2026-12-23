import Foundation
import TermioCore

/// Why a change waits for a person.
public enum OrphanReason: Sendable, Equatable {
    /// "You no longer have access to <vault>".
    case lostAccess
    /// Made before this user lost the vault, which is back now.
    case earlierAccess
    /// "You can only view <vault>".
    case readOnly
    /// The vault is full.
    case limitExceeded
    /// The server does not accept it.
    case invalid
    case tooLarge
    /// The current version of the item can't be read, and sending the change would replace it.
    case unreadable
}

/// One local change the server does not have and that is not sent by itself.
public struct OrphanedChange: Sendable, Equatable, Identifiable {
    /// Names the change in the calls about it.
    public struct ID: Sendable, Hashable { // swiftlint:disable:this type_name
        var isKept: Bool
        var rowId: Int64

        public init(isKept: Bool, rowId: Int64) {
            self.isKept = isKept
            self.rowId = rowId
        }
    }

    public var id: ID
    public var reason: OrphanReason
    /// The item with the change, or the item to delete. nil when it cannot be shown: its key is not
    /// here, or nothing of it is left.
    public var item: VaultItem?
    /// It deletes the item.
    public var isDelete: Bool
    /// The vault has another version now than the one this change was made on: ask whether to
    /// replace it.
    public var hasChangedSince: Bool

    public init(id: ID, reason: OrphanReason, item: VaultItem?, isDelete: Bool = false, hasChangedSince: Bool = false) {
        self.id = id
        self.reason = reason
        self.item = item
        self.isDelete = isDelete
        self.hasChangedSince = hasChangedSince
    }
}

/// Local changes that wait for a person (`docs/E2E-vaults.md` §9.3): offer "Send to <vault>"
/// ("Try again" for refused ones), "Copy to another vault" and "Discard". Nothing drops them
/// without that choice.
public struct OrphanedChanges: Sendable, Equatable, Identifiable {
    public var id: VaultID { vault.id }
    /// Where they were made.
    public var vault: Vault
    /// In the order they were made.
    public var changes: [OrphanedChange]
    /// This user has no access to the vault now.
    public var lostAccess: Bool
    /// The user may write there, and the vault is up to date.
    public var canSend: Bool

    /// The edited items, without the deletes.
    public var items: [VaultItem] { changes.filter { !$0.isDelete }.compactMap(\.item) }

    public init(vault: Vault, changes: [OrphanedChange], lostAccess: Bool, canSend: Bool) {
        self.vault = vault
        self.changes = changes
        self.lostAccess = lostAccess
        self.canSend = canSend
    }
}

/// An item of the vault that does not open on this Mac (`docs/E2E-vaults.md` §8.4). Offer "Restore
/// the last readable version", when there is one, and "Delete", each with a confirmation.
public struct UnreadableItem: Sendable, Equatable, Identifiable {
    public var id: ItemID
    /// The version before it, which the vault goes on showing; nil when none ever opened.
    public var lastReadable: VaultItem?

    public init(id: ItemID, lastReadable: VaultItem?) {
        self.id = id
        self.lastReadable = lastReadable
    }
}

/// What the user has to know about a change of the recovery key whose answer was lost
/// (`docs/E2E.md` §5.4).
public enum RecoveryKeyNotice: String, Codable, Sendable, Equatable {
    /// Not settled yet.
    case unconfirmed
    case newKeyWorks
    case previousKeyWorks
    /// Neither of the two works.
    case changedElsewhere
}

/// A new recovery key.
public struct RecoveryKeyChange: Sendable, Equatable, CustomStringConvertible {
    /// 13 groups of 4. Show it once, also when it is not confirmed; never log or store it.
    public let recoveryKey: String
    /// False when no answer came: the previous key may still be the one that works.
    public let isConfirmed: Bool

    public init(recoveryKey: String, isConfirmed: Bool) {
        self.recoveryKey = recoveryKey
        self.isConfirmed = isConfirmed
    }

    public var description: String { "RecoveryKeyChange(redacted, confirmed: \(isConfirmed))" }
}
