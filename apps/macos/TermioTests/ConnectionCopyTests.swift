import SSHTransport
import Testing

@Suite struct ConnectionCopyTests {
    @Test func passwordPromptAndRetry() {
        let first = ConnectionCopy.prompt(.password(user: "ops", host: "192.0.2.1", isRetry: false), keyLabel: nil)
        #expect(first.title.contains("ops@192.0.2.1"))
        #expect(first.isSecure)
        #expect(first.error == nil)
        let retry = ConnectionCopy.prompt(.password(user: "ops", host: "192.0.2.1", isRetry: true), keyLabel: nil)
        #expect(retry.error != nil)
    }

    @Test func passphraseUsesKeyLabel() {
        let text = ConnectionCopy.prompt(.passphrase(keyPath: "/tmp/x", isRetry: false), keyLabel: "deploy")
        #expect(text.message?.contains("deploy") == true)
        #expect(text.message?.contains("/tmp/x") == false)
    }

    @Test func verificationCodesAreVisible() {
        let code = ConnectionCopy.prompt(.keyboardInteractive(user: "u", host: "h", prompt: "Verification code:", isRetry: false), keyLabel: nil)
        #expect(!code.isSecure)
        let password = ConnectionCopy.prompt(.keyboardInteractive(user: "u", host: "h", prompt: "Password:", isRetry: false), keyLabel: nil)
        #expect(password.isSecure)
    }

    @Test func confirmAndNoticeHaveNoField() {
        #expect(ConnectionCopy.prompt(.confirm(text: "Allow?"), keyLabel: nil).fieldLabel == nil)
        #expect(ConnectionCopy.prompt(.notice(text: "Touch key"), keyLabel: nil).fieldLabel == nil)
    }

    @Test func everyFailureHasText() {
        let failures: [SSHFailure] = [
            .dns(host: "a.example.com"), .refused(host: "h", port: 22), .unreachable("no route"), .timeout,
            .authFailed(methods: ["publickey"]), .authFailed(methods: []),
            .hostKeyChanged(HostKeyChange(host: "h", keyType: "ED25519", expectedFingerprint: nil, presentedFingerprint: "x")),
            .hostKeyRejected, .negotiation(what: "cipher", theirOffer: ["3des-cbc"]), .closedByRemote, .keepaliveTimeout,
            .cancelled, .setup("missing helper"), .other(exitCode: 255, lastLines: []),
        ]
        for failure in failures {
            let text = ConnectionCopy.failure(failure)
            #expect(!text.title.isEmpty)
            #expect(!text.detail.isEmpty)
        }
        #expect(ConnectionCopy.failure(.negotiation(what: "cipher", theirOffer: ["3des-cbc"])).detail.contains("3des-cbc"))
    }
}
