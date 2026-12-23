import APIKit
import Foundation
import TermioCore
import VaultCrypto

/// Per-vault runtime state. Plaintext (the snapshot) and vault keys live only here, in memory.
struct VaultRuntime {
    var info: APIVault
    var cursor: Int
    /// The newest grant this device ever opened (§6.4): never goes back.
    var localMaxKeyVersion: Int
    var keys: [Int: VaultKey] = [:]
    var snapshot: VaultSnapshot
    var phase: VaultSyncStatus.Phase = .syncing
    var lastSyncedAt: Date?
    /// This user left, was removed, or the vault was deleted. It stays for the changes kept from it.
    var removed: Bool
    var position: Int
    /// The ``oldestVisibleKeyVersion`` of ``snapshot``.
    var builtFor: Int?

    var id: VaultID { snapshot.vault.id }
    var currentKey: VaultKey? { keys[localMaxKeyVersion] }
    var hasCurrentKey: Bool { currentKey?.keyVersion == info.keyVersion }
    var isOwner: Bool { info.me.role == .owner }
    /// An active owner or manager: may grant, rotate and change access.
    var isActiveGranter: Bool { !removed && info.me.state == .active && info.me.role.isManagerOrAbove }

    /// Items under an older key are stale and hidden (§8.4), except while this device catches up with
    /// a newer key: then the ones it accepted before stay visible. nil shows nothing: a pending member
    /// has no access.
    var oldestVisibleKeyVersion: Int? {
        if removed || info.me.state == .pending { return nil }
        if phase == .waitingForKey || cursor < info.changeSeq { return 0 }
        return max(info.keyVersion, localMaxKeyVersion)
    }

    /// Writes are refused for viewers and while the key state is not trustworthy.
    var isReadOnly: Bool {
        removed || info.me.role == .viewer || phase.isBlocked || phase == .waitingForKey || currentKey == nil
    }
}
