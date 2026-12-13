import Foundation

extension SyncError: LocalizedError {
    /// A sentence the UI can show as is (English). Never contains keys or plaintext.
    public var errorDescription: String? {
        switch self {
        case .notSignedIn: "You are signed out. Sign in again."
        case .locked: "Your vaults are locked on this Mac. Sign in again to unlock them."
        case .malformedServerData: "The server sent data this app cannot read."
        case .keysDoNotMatchAccount: "These keys do not belong to this account. Nothing was saved."
        case .recoveryKeyTypo: "That recovery key has a typo. Check it and try again."
        case .wrongRecoveryKey: "That recovery key does not open this account."
        case .recoveryConfirmationMismatch: "The groups you typed do not match your recovery key."
        case let .unsyncedChanges(count):
            count == 1 ? "1 change has not synced yet and will be lost." : "\(count) changes have not synced yet and will be lost."
        case .readOnly: "You can only view this vault."
        case .waitingForKey: "This vault was re-keyed. Changes are paused until this Mac receives the new key."
        case .vaultKeyUnavailable: "This vault's key is not available on this Mac yet."
        case .notOwner: "Only the vault owner can do that."
        case .securityKeyChanged: "This person's security key changed. Verify them again before sharing."
        case .memberNotVerified: "A member has not been verified, so the vault key cannot be shared with them."
        case .invitationRoundChanged: "The invitation changed after you compared the code. Start over."
        case .commitmentMismatch: "The verification failed, so someone may be intercepting it. Start over."
        case .pairingDenied: "The request was denied."
        case .pairingExpired: "The request expired. Start again."
        case .rotationFailed: "The vault's keys could not be rotated. It will be tried again on the next sync."
        case .invalidState: "That cannot be done right now."
        }
    }
}
