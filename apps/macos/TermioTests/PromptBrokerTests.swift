import SSHTransport
import Testing

@MainActor
@Suite struct PromptBrokerTests {
    @Test func answersInOrder() async {
        let broker = PromptBroker()
        let responder = broker.responder
        let first = Task { await responder.respond(to: .password(user: "u", host: "h", isRetry: false)) }
        await waitUntil { broker.pending != nil }
        let second = Task { await responder.confirmHostKey(UnknownHostKey(host: "h", keyType: "ED25519", fingerprint: "SHA256:x")) }
        try? await Task.sleep(for: .milliseconds(50))
        guard case .auth = broker.pending?.question else { Issue.record("expected the password first"); return }
        broker.answer("secret")
        #expect(await first.value == "secret")
        await waitUntil { if case .hostKey = broker.pending?.question { true } else { false } }
        broker.decide(.trustAndSave)
        #expect(await second.value == .trustAndSave)
        #expect(broker.pending == nil)
    }

    @Test func cancelAllRejectsEverything() async {
        let broker = PromptBroker()
        let responder = broker.responder
        let text = Task { await responder.respond(to: .passphrase(keyPath: nil, isRetry: false)) }
        await waitUntil { broker.pending != nil }
        let key = Task { await responder.confirmHostKey(UnknownHostKey(host: "h", keyType: "RSA", fingerprint: "SHA256:y")) }
        try? await Task.sleep(for: .milliseconds(50))
        broker.cancelAll()
        #expect(await text.value == nil)
        #expect(await key.value == .reject)
    }

    @Test func savePasswordOnlyForPasswordPrompts() async {
        let broker = PromptBroker()
        var saved: [String] = []
        broker.onSavePassword = { saved.append($0) }
        let responder = broker.responder
        let kbd = Task { await responder.respond(to: .keyboardInteractive(user: "u", host: "h", prompt: "Code:", isRetry: false)) }
        await waitUntil { broker.pending != nil }
        broker.answer("123456", savePassword: true)
        _ = await kbd.value
        let password = Task { await responder.respond(to: .password(user: "u", host: "h", isRetry: false)) }
        await waitUntil { broker.pending != nil }
        broker.answer("pw", savePassword: true)
        _ = await password.value
        #expect(saved == ["pw"])
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0 ..< 200 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}
