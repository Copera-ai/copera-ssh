import SSHTransport
import TermioCore

/// How a connection stage shows on the session tab.
enum SessionStateMapping {
    /// - Parameters:
    ///   - hadShell: the tab reached a shell before (a later drop is "disconnected", not "failed").
    ///   - problem: the plan could not start (missing username, unreadable key).
    static func state(stage: SessionStage?, hadShell: Bool, problem: Bool) -> SessionState {
        if problem { return hadShell ? .disconnected : .failed }
        switch stage {
        case .shell: return .connected
        case .failed: return hadShell ? .disconnected : .failed
        case .closed: return hadShell ? .connected : .failed
        case .none, .resolving, .connecting, .hostKey, .authenticating, .authenticated:
            return hadShell ? .disconnected : .connecting
        }
    }

    /// The disconnected toast shows over the terminal (after a shell, while not connected).
    static func showsToast(stage: SessionStage?, hadShell: Bool) -> Bool {
        guard hadShell else { return false }
        switch stage {
        case .shell, .closed: return false
        default: return true
        }
    }
}
