import APIKit
import Foundation
import VaultCrypto

// A new recovery key (`docs/E2E.md` §5.4). Here because a change whose answer was lost is settled by
// a later sync.
extension SyncedVaultRepository {
    private static let maxRecoveryAttempts = 3

    /// What to tell the user about their recovery key, also after a restart.
    public func recoveryKeyNotice() -> RecoveryKeyNotice? { (try? cache.read { try $0.recoveryChange() })?.notice }

    /// The user read how the change ended. One that is not settled yet stays.
    public func acknowledgeRecoveryKeyNotice() throws {
        try cache.write { db in
            if let change = try db.recoveryChange(), change.notice != .unconfirmed { try db.saveRecoveryChange(nil) }
        }
    }

    /// `PUT /keys/recovery` ✱: uploads a new recovery key and makes sure which one works. When that
    /// cannot be known now, the new key is returned all the same, not confirmed: the previous one
    /// may be dead already. A failure other than `recoveryKeyChangedElsewhere` means that the
    /// previous key goes on working.
    func rotateRecoveryKey() async throws -> RecoveryKeyChange {
        await acquireNetwork()
        defer { releaseNetwork() }
        // From the server: another device may have changed it since this one unlocked.
        guard let previous = try await api.keyBundle()?.recoveryWrap else { throw SyncError.invalidState("account has no keys") }
        let rotated = try RecoveryPath.rotate(accountKey: context.accountKey, userId: context.userId)
        let change = RecoveryChange(sent: rotated.recoveryWrap.base64URLString, previous: previous, notice: .unconfirmed)
        // Stored before the upload, so a restart in the middle is settled too.
        let before = try cache.write { db in
            let before = try db.recoveryChange()
            try db.saveRecoveryChange(change)
            return before
        }
        for attempt in 0..<Self.maxRecoveryAttempts {
            do {
                try await api.putRecoveryWrap(change.sent, proof: context.accountKey.ownerProof)
                confirm(change)
                return RecoveryKeyChange(recoveryKey: rotated.recoveryKey.encoded, isConfirmed: true)
            } catch where attempt == 0 && LostAnswer.isSettled(error) {
                try cache.write { try $0.saveRecoveryChange(before) } // Nothing changed: the user's key goes on working.
                throw error
            } catch {
                // It may have arrived.
            }
            let current: String?
            do { current = try await api.keyBundle()?.recoveryWrap } catch { break }
            if current == change.sent {
                confirm(change)
                return RecoveryKeyChange(recoveryKey: rotated.recoveryKey.encoded, isConfirmed: true)
            }
            if current != change.previous {
                try cache.write { try $0.saveRecoveryChange(nil) }
                throw SyncError.recoveryKeyChangedElsewhere
            }
        }
        requestSync(refresh: true)
        return RecoveryKeyChange(recoveryKey: rotated.recoveryKey.encoded, isConfirmed: false)
    }

    /// In a round. An answer that says nothing leaves it for the next one.
    func settleRecoveryKey() async throws {
        guard let change = try cache.read({ try $0.recoveryChange() }), change.notice == .unconfirmed else { return }
        do {
            var current = try await api.keyBundle()?.recoveryWrap
            if current == change.previous {
                do {
                    try await api.putRecoveryWrap(change.sent, proof: context.accountKey.ownerProof)
                    current = change.sent
                } catch let error as APIError where error.status < 500 && error.retryAfter == nil {
                    try settle(change, .previousKeyWorks) // The server refuses the new one.
                    return
                }
            }
            if current == change.sent { confirm(change) }
            try settle(change, current == change.sent ? .newKeyWorks : .changedElsewhere)
        } catch is APIError {
            // Not now, and it does not stop the vaults.
        }
    }

    private func settle(_ change: RecoveryChange, _ notice: RecoveryKeyNotice) throws {
        var settled = change
        settled.notice = notice
        try cache.write { try $0.saveRecoveryChange(settled) }
        post(.recoveryKey(notice))
    }

    /// The new key works, and the user has to see it: when the cache cannot take it now, the next
    /// sync finds the change unsettled and settles it.
    private func confirm(_ change: RecoveryChange) {
        try? cache.write { db in
            try db.saveRecoveryChange(nil)
            if var account = try db.accountMeta() {
                account.bundle.recoveryWrap = change.sent
                try db.saveAccountMeta(account)
            }
        }
    }
}
