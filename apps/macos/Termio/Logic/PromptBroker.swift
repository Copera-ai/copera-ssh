import Foundation
import Observation
import SSHTransport

/// Bridges the transport's `PromptResponder` (called off the main actor) to the UI: one question
/// at a time is `pending`; the view answers it with `answer(_:)` / `decide(_:)`. Used by the
/// connecting screen and the SFTP pane's host picker.
@MainActor
@Observable
final class PromptBroker {
    enum Question: Equatable, Sendable {
        case auth(AuthPrompt)
        case hostKey(UnknownHostKey)
    }

    struct Pending: Identifiable, Equatable {
        let id = UUID()
        let question: Question
    }

    private(set) var pending: Pending?
    /// "Save password to host" was ticked when the last password was answered.
    @ObservationIgnored var onSavePassword: ((String) -> Void)?

    @ObservationIgnored private var waiting: [(Pending, CheckedContinuation<Answer, Never>)] = []

    enum Answer: Sendable {
        case text(String?)
        case hostKey(HostKeyDecision)
    }

    init() {}

    /// The `PromptResponder` handed to the transport.
    nonisolated var responder: any PromptResponder { Responder(broker: self) }

    func ask(_ question: Question) async -> Answer {
        await withCheckedContinuation { continuation in
            let item = Pending(question: question)
            waiting.append((item, continuation))
            if pending == nil { pending = item }
        }
    }

    /// Answers the pending auth question; nil cancels (ssh is terminated).
    func answer(_ text: String?, savePassword: Bool = false) {
        if savePassword, let text, case .auth(.password) = pending?.question { onSavePassword?(text) }
        resume(.text(text))
    }

    func decide(_ decision: HostKeyDecision) { resume(.hostKey(decision)) }

    /// Cancels every open question (tab closed, Close pressed).
    func cancelAll() {
        let all = waiting
        waiting = []
        pending = nil
        for (item, continuation) in all {
            if case .hostKey = item.question { continuation.resume(returning: .hostKey(.reject)) } else {
                continuation.resume(returning: .text(nil))
            }
        }
    }

    private func resume(_ answer: Answer) {
        guard let current = pending, let index = waiting.firstIndex(where: { $0.0.id == current.id }) else { return }
        let continuation = waiting.remove(at: index).1
        pending = waiting.first?.0
        continuation.resume(returning: answer)
    }
}

private struct Responder: PromptResponder {
    let broker: PromptBroker

    func respond(to prompt: AuthPrompt) async -> String? {
        if case let .text(value) = await broker.ask(.auth(prompt)) { return value }
        return nil
    }

    func confirmHostKey(_ key: UnknownHostKey) async -> HostKeyDecision {
        if case let .hostKey(decision) = await broker.ask(.hostKey(key)) { return decision }
        return .reject
    }
}
