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
    /// The vault is read-only for this user, waiting for access, or its key state forbids writes.
    case readOnly(VaultID)
    /// "Waiting for new key": the vault was re-keyed and this device has not received its new
    /// grant yet. It shows the last accepted items, read-only; writes resume once the grant
    /// arrives.
    case waitingForKey(VaultID)
    /// The vault key is not available on this device (yet).
    case vaultKeyUnavailable(VaultID)
    /// The operation needs the owner or a manager of the vault.
    case notManager(VaultID)
    /// "<name>'s security key changed": the pinned key differs from the published one.
    case securityKeyChanged(userId: String)
    /// The re-fetched verification differs from the round or nonces the code was computed
    /// from: start over.
    case verificationRoundChanged
    /// The server says the verification is complete, and this user has not compared the codes.
    case verificationNotCompared
    /// The other side's nonce does not open its commitment (someone may be intercepting).
    case commitmentMismatch
    case pairingDenied
    case pairingExpired
    /// Rotation kept conflicting after retries.
    case rotationFailed
    /// The recovery key was changed on another device at the same time: the new one was not made.
    case recoveryKeyChangedElsewhere
    /// The item does not fit in a sealed envelope (65,532 bytes of JSON).
    case itemTooLarge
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
        /// "Waiting for access": my member record is `pending` (no grant yet). Nothing to show.
        case waitingForAccess
        /// My grant comes from a granter whose pinned key no longer matches (or whose pin does
        /// not open): the grant is not opened and the vault is not usable.
        case granterKeyChanged(userId: String)
        /// "This vault's key was rolled back by the server": read-only.
        case keyRolledBack
        /// The owner's app is rotating keys after a member left or was removed.
        case rotating
        case error(String)

        /// The key is missing or not to be trusted: no pull, no writes.
        var isBlocked: Bool {
            switch self {
            case .waitingForAccess, .granterKeyChanged, .keyRolledBack: true
            default: false
            }
        }
    }

    public var phase: Phase
    /// Local changes the server does not have, ``refusedChanges`` included.
    public var pendingChanges: Int
    /// Those that wait for a person: ``SyncedVaultRepository/orphanedChanges()``.
    public var refusedChanges: Int
    /// "N items in <vault> can't be read": ``SyncedVaultRepository/unreadableItems(of:)``.
    public var unreadableItems: Int
    /// Viewer role, or a key state that forbids writes.
    public var readOnly: Bool
    public var lastSyncedAt: Date?
    /// The snapshot is the last accepted state before a newer key version: show it marked stale.
    public var showsStaleItems: Bool

    /// The only state to show as "synced": nothing waits, and nothing was refused.
    public var isFullySynced: Bool { phase == .synced && pendingChanges == 0 }

    public init(
        phase: Phase = .syncing, pendingChanges: Int = 0, readOnly: Bool = false, lastSyncedAt: Date? = nil,
        showsStaleItems: Bool = false, refusedChanges: Int = 0, unreadableItems: Int = 0
    ) {
        self.refusedChanges = refusedChanges
        self.unreadableItems = unreadableItems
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
        /// This is you.
        case me
        /// My pin about them is `verified` (opened under label `pin`) and matches their key.
        case verified
        /// My pin is `tofu` and matches, or I hold no pin yet: "Unverified" ("Verify…").
        case unverified
        /// "<name>'s security key changed": the pin that counts (§7.5) does not match their key, or
        /// must open and does not.
        case keyChanged
        /// No key bundle yet: "Not set up yet".
        case notSetUp
    }

    public var id: String { userId }
    public var userId: String
    public var email: String
    public var name: String
    /// Effective role (highest across sources).
    public var role: APIRole
    public var state: APIMemberState
    /// Why they are a member (`[]` for an owner with no entry).
    public var sources: [APISource]
    public var keyStatus: KeyStatus
    /// Their key is not the one this Mac remembers: offer "Forget security key…"
    /// (``SyncedVaultRepository/forgetSecurityKey(of:in:)``), never as part of another action.
    public var canForgetKey: Bool

    public init(
        userId: String, email: String, name: String, role: APIRole, state: APIMemberState = .active,
        sources: [APISource] = [], keyStatus: KeyStatus, canForgetKey: Bool = false
    ) {
        self.canForgetKey = canForgetKey
        self.userId = userId
        self.email = email
        self.name = name
        self.role = role
        self.state = state
        self.sources = sources
        self.keyStatus = keyStatus
    }
}

/// Something the UI may want to react to besides item changes.
public enum SyncNotification: Sendable, Equatable {
    /// A verification I am party to changed (SSE `verification`).
    case verification(id: String, vaultId: String, status: APIVerificationStatus, round: Int)
    case pairing(APIPairingRequest)
    case membership(vaultId: String)
    /// Ownership was transferred or passed by succession (`owner-changed`).
    case ownerChanged(vaultId: String, ownerId: String)
    case statusChanged(VaultID)
    /// "Some items could not be moved to <destination>. They are still in <source>." The changes the
    /// destination refused are in ``SyncedVaultRepository/orphanedChanges()``.
    case moveStopped(source: VaultID, destination: VaultID)
    /// A change of the recovery key was settled: ``SyncedVaultRepository/recoveryKeyNotice()``.
    case recoveryKey(RecoveryKeyNotice)
    /// The server ended the session (device removed, password changed elsewhere): sign in again.
    case signedOut
}
