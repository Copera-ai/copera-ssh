import Foundation
import Observation

/// UI-only sub-steps of the account screens. Kept outside the views so DEBUG automation can
/// put a screen in any step; the account state itself stays in `AccountModel`.
@MainActor
@Observable
final class AccountScreenState {
    enum AuthMode: Equatable {
        case signIn
        case register
    }

    enum RecoveryStep: Equatable {
        /// Show the key, Copy / Save, "I saved it".
        case show
        /// Re-type the asked groups.
        case confirm
    }

    var authMode: AuthMode = .signIn
    var recoveryStep: RecoveryStep = .show
    /// "I saved it somewhere safe" is checked.
    var savedRecoveryKey = false
    /// Approve this Mac: the "Use recovery key" form is open instead of pairing.
    var usesRecoveryKey = false
    /// The device-approval sheet belongs to the Settings window (started there) instead of the app.
    var approvalInSettings = false

    /// Back to the first step of every screen.
    func reset() {
        authMode = .signIn
        recoveryStep = .show
        savedRecoveryKey = false
        usesRecoveryKey = false
    }

    /// A new recovery key is on screen: start at "show".
    func startRecovery() {
        recoveryStep = .show
        savedRecoveryKey = false
    }
}
