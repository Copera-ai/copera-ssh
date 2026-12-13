import Foundation
import SSHTransport

/// The connecting screen's step track: connect → (host key, only when it had to be confirmed) →
/// shell. Pure mapping from the transport stage so it can be tested.
struct ConnectionTrack: Equatable {
    enum Step: Equatable {
        case connect
        case hostKey
        case shell
    }

    enum NodeState: Equatable {
        case pending
        /// In progress: spinner around the node.
        case active
        case done
        case failed
    }

    struct Node: Equatable {
        var step: Step
        var state: NodeState
        /// The node waits for the user (prompt on screen): the glyph becomes a person.
        var waitsForUser = false
    }

    var nodes: [Node]
    /// 0…1: how much of the line is filled.
    var fill: Double
    var failed: Bool

    /// - Parameters:
    ///   - stage: the controller's stage (nil before the first connect).
    ///   - showsHostKeyStep: an unknown host key was (or is being) confirmed on this attempt.
    ///   - waitingForUser: a prompt is on screen.
    init(stage: SessionStage?, showsHostKeyStep: Bool, waitingForUser: Bool) {
        let steps: [Step] = showsHostKeyStep ? [.connect, .hostKey, .shell] : [.connect, .shell]
        let failed = stage?.failure != nil
        let finished: Bool = if case .shell = stage { true } else if case .closed = stage { true } else { false }
        let activeIndex: Int = switch stage {
        case .none, .resolving, .connecting: 0
        case .hostKey: showsHostKeyStep ? 1 : 0
        case .authenticating, .authenticated: showsHostKeyStep ? 1 : 0
        case .shell, .closed, .failed: steps.count - 1
        }
        nodes = steps.enumerated().map { index, step in
            let state: NodeState = if failed {
                .failed
            } else if finished || index < activeIndex {
                .done
            } else if index == activeIndex {
                .active
            } else {
                .pending
            }
            return Node(step: step, state: state, waitsForUser: waitingForUser && state == .active)
        }
        self.failed = failed
        fill = failed || finished ? 1 : Double(activeIndex) / Double(max(1, steps.count - 1))
    }
}
