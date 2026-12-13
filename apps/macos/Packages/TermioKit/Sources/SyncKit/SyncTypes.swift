import APIKit
import Foundation
import TermioCore

/// Errors SyncKit reports to the UI. Messages never contain keys, tokens or plaintext.
public enum SyncError: Error, Equatable, Sendable {
    case notSignedIn
    /// The operation needs an unlocked account (keys on this device).
    case locked
    /// The server sent a value that does not decode (bad base64url, id, …).
    case malformedServerData(String)
    /// §4.5: the unwrapped keys do not belong to this account. Nothing was stored.
    case keysDoNotMatchAccount
    /// Recovery key typo (length, character or checksum).
    case recoveryKeyTypo
    /// The recovery key is well formed but does not open the account.
    case wrongRecoveryKey
    /// The re-typed recovery key groups do not match.
    case recoveryConfirmationMismatch
    /// Sign-out would discard unsynced changes; call again with `force: true` after warning.
    case unsyncedChanges(Int)
    /// The vault is read-only for this user or waiting for verification / rolled back.
    case readOnly(VaultID)
    /// "Waiting for new key": the vault was re-keyed and this device has not received its new
    /// grant yet. It shows the last accepted items, read-only; writes resume once the grant
    /// arrives.
    case waitingForKey(VaultID)
    /// The vault key is not available on this device (yet).
    case vaultKeyUnavailable(VaultID)
    case notOwner(VaultID)
    /// "<name>'s security key changed": the pinned key differs from the published one.
    case securityKeyChanged(userId: String)
    /// A member has no pin, so the owner cannot grant to a verified key.
    case memberNotVerified(userId: String)
    /// The invitation round changed after the code was compared: start over.
    case invitationRoundChanged
    /// The other side's nonce does not open its commitment (someone may be intercepting).
    case commitmentMismatch
    case pairingDenied
    case pairingExpired
    /// Rotation kept conflicting after retries.
    case rotationFailed
    /// An operation was called in a state that does not allow it.
    case invalidState(String)
}

/// Sync state of one vault, as the vault switcher and status bar render it.
public struct VaultSyncStatus: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case synced
        case syncing
        /// No connection; local edits are queued.
        case offline
        /// "Waiting for new key": items sealed under a newer key than the grant we hold.
        /// The vault is read-only until the grant arrives.
        case waitingForKey
        /// Shared vault without a usable owner pin: "Waiting for verification". Not usable.
        case waitingForVerification
        /// "This vault's key was rolled back by the server": read-only.
        case keyRolledBack
        /// The owner's app is rotating keys after a member left or was removed.
        case rotating
        case error(String)
    }

    public var phase: Phase
    /// Local changes not yet accepted by the server.
    public var pendingChanges: Int
    /// Viewer role, or a key state that forbids writes.
    public var readOnly: Bool
    public var lastSyncedAt: Date?
    /// The snapshot is the last accepted state before a newer key version: show it marked stale.
    public var showsStaleItems: Bool

    public init(
        phase: Phase = .syncing, pendingChanges: Int = 0, readOnly: Bool = false, lastSyncedAt: Date? = nil,
        showsStaleItems: Bool = false
    ) {
        self.showsStaleItems = showsStaleItems
        self.phase = phase
        self.pendingChanges = pendingChanges
        self.readOnly = readOnly
        self.lastSyncedAt = lastSyncedAt
    }
}

/// A member as the members screen shows it.
public struct VaultMemberInfo: Sendable, Equatable, Identifiable {
    public enum KeyStatus: Sendable, Equatable {
        /// The pinned key equals the published one.
        case verified
        /// "<name>'s security key changed": stop granting to / accepting grants from them.
        case keyChanged
        /// No pin to compare (e.g. the owner seen from a member before step 7).
        case unverified
        /// This is you.
        case me
    }

    public var id: String { userId }
    public var userId: String
    public var email: String
    public var name: String
    public var role: APIRole
    public var keyStatus: KeyStatus

    public init(userId: String, email: String, name: String, role: APIRole, keyStatus: KeyStatus) {
        self.userId = userId
        self.email = email
        self.name = name
        self.role = role
        self.keyStatus = keyStatus
    }
}

/// Local changes for a vault this user can no longer write to (`docs/E2E.md` §9.3):
/// "You no longer have access to <vault>. N unsynced changes" with "Copy to another vault"
/// or "Discard".
public struct OrphanedChanges: Sendable, Equatable, Identifiable {
    public var id: VaultID { vault.id }
    public var vault: Vault
    /// Decrypted items (nil entries: deletes that can no longer be applied are not listed).
    public var items: [VaultItem]
    /// `true` when the vault is gone; `false` when the server refused writes (viewer).
    public var lostAccess: Bool

    public init(vault: Vault, items: [VaultItem], lostAccess: Bool) {
        self.vault = vault
        self.items = items
        self.lostAccess = lostAccess
    }
}

/// Something the UI may want to react to besides item changes.
public enum SyncNotification: Sendable, Equatable {
    case invitation(id: String, vaultId: String, status: APIInvitationStatus)
    case pairing(APIPairingRequest)
    case membership(vaultId: String)
    case statusChanged(VaultID)
    /// The server ended the session (device removed, password changed elsewhere): sign in again.
    case signedOut
}
