import Foundation

extension OpenSSHSession {
    /// Handles one askpass request for this session (prompt or LocalCommand event).
    /// Replies are secrets: never logged.
    func handleAskpass(_ request: AskpassRequest) async -> String? {
        if let event = request.event {
            if event == "authenticated" { advance(to: .authenticated) }
            return nil
        }
        let kind = PromptClassifier.classify(prompt: request.prompt, hint: request.hint)
        switch kind {
        case let .hostKeyUnknown(key):
            advance(to: .hostKey(keyType: key.keyType, fingerprint: key.fingerprint))
            let decision = await self.request.prompts.confirmHostKey(key)
            state.withLock { $0.hostKeyDecision = decision }
            guard decision != .reject else {
                cancelByUser()
                return nil
            }
            return "yes"
        case .notice:
            // ssh doesn't wait for an answer to a notice; show it without blocking.
            if let prompt = kind.prompt(isRetry: false) {
                let responder = self.request.prompts
                Task.detached { _ = await responder.respond(to: prompt) }
            }
            return ""
        case .confirm:
            // Agent confirmation: a refusal only declines that key, ssh moves on.
            guard let prompt = kind.prompt(isRetry: false) else { return nil }
            return await self.request.prompts.respond(to: prompt)
        default:
            return await answerSecret(kind, text: request.prompt)
        }
    }

    /// Password, passphrase, keyboard-interactive and generic prompts. The vault password answers
    /// the first password-like prompt silently; a repeated prompt is a retry and goes to the user.
    private func answerSecret(_ kind: PromptKind, text: String) async -> String? {
        let isRetry = state.withLock { !$0.seenPrompts.insert(text).inserted }
        if !isRetry, let stored = storedAnswer(for: kind) {
            advance(to: .authenticating(method: Self.method(for: kind)))
            return stored
        }
        guard let prompt = kind.prompt(isRetry: isRetry) else { return nil }
        advance(to: .authenticating(method: Self.method(for: kind)))
        guard let reply = await request.prompts.respond(to: prompt) else {
            cancelByUser()
            return nil
        }
        return reply
    }

    private func storedAnswer(for kind: PromptKind) -> String? {
        guard let password = request.password else { return nil }
        switch kind {
        case .password:
            return password
        case let .keyboardInteractive(_, _, label) where label.lowercased().hasPrefix("password"):
            return password
        default:
            return nil
        }
    }

    private static func method(for kind: PromptKind) -> String? {
        switch kind {
        case .password: "password"
        case .keyboardInteractive: "keyboard-interactive"
        case .passphrase: "publickey"
        default: nil
        }
    }
}
