@testable import SSHTransport
import Testing

/// Every prompt recorded from OpenSSH 10.3 in docs/spikes.md (S1 table).
@Suite struct PromptClassifierTests {
    @Test func password() {
        #expect(PromptClassifier.classify(prompt: "pw@127.0.0.1's password: ", hint: nil) == .password(user: "pw", host: "127.0.0.1"))
    }

    @Test func passwordWithAtInUser() {
        #expect(PromptClassifier.classify(prompt: "me@corp@10.0.0.1's password: ", hint: nil) == .password(user: "me@corp", host: "10.0.0.1"))
    }

    @Test func keyboardInteractiveRound() {
        #expect(
            PromptClassifier.classify(prompt: "(kbd@127.0.0.1) Password: ", hint: nil)
                == .keyboardInteractive(user: "kbd", host: "127.0.0.1", prompt: "Password:")
        )
        #expect(
            PromptClassifier.classify(prompt: "(kbd@127.0.0.1) Verification code: ", hint: nil)
                == .keyboardInteractive(user: "kbd", host: "127.0.0.1", prompt: "Verification code:")
        )
    }

    @Test func passphraseForKeyFile() {
        #expect(PromptClassifier.classify(prompt: "Enter passphrase for key '/path/k': ", hint: nil) == .passphrase(keyPath: "/path/k"))
    }

    @Test func passphraseFromStdin() {
        #expect(PromptClassifier.classify(prompt: "Enter passphrase for (stdin): ", hint: nil) == .passphrase(keyPath: nil))
    }

    @Test func unknownHostKey() {
        let prompt = """
        The authenticity of host '[127.0.0.1]:2222 ([127.0.0.1]:2222)' can't be established.
        ED25519 key fingerprint is: SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU.
        This key is not known by any other names.
        Are you sure you want to continue connecting (yes/no/[fingerprint])?
        """
        let expected = UnknownHostKey(host: "[127.0.0.1]:2222", keyType: "ED25519", fingerprint: "SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU")
        #expect(PromptClassifier.classify(prompt: prompt, hint: nil) == .hostKeyUnknown(expected))
    }

    @Test func unknownHostKeyOldWording() {
        let prompt = "The authenticity of host 'example.org (192.0.2.1)' can't be established.\n"
            + "RSA key fingerprint is SHA256:abc+/def.\nAre you sure you want to continue connecting (yes/no)? "
        #expect(
            PromptClassifier.classify(prompt: prompt, hint: nil)
                == .hostKeyUnknown(UnknownHostKey(host: "example.org", keyType: "RSA", fingerprint: "SHA256:abc+/def"))
        )
    }

    @Test func agentConfirmUsesHint() {
        let text = "Allow use of key s1c?\nKey fingerprint SHA256:xyz."
        #expect(PromptClassifier.classify(prompt: text, hint: "confirm") == .confirm(text))
    }

    @Test func confirmHintBeatsText() {
        #expect(PromptClassifier.classify(prompt: "pw@h's password: ", hint: "confirm") == .confirm("pw@h's password:"))
    }

    @Test func fidoNotice() {
        let text = "Confirm user presence for key ED25519-SK SHA256:xyz"
        #expect(PromptClassifier.classify(prompt: text, hint: "none") == .notice(text))
    }

    @Test func unknownTextIsGeneric() {
        #expect(PromptClassifier.classify(prompt: "Enter PIN for token: ", hint: nil) == .generic("Enter PIN for token:"))
    }

    @Test func retryFlagReachesThePrompt() {
        let kind = PromptKind.password(user: "u", host: "h")
        #expect(kind.prompt(isRetry: true) == .password(user: "u", host: "h", isRetry: true))
        #expect(kind.prompt(isRetry: true)?.isRetry == true)
        #expect(PromptKind.hostKeyUnknown(UnknownHostKey(host: "h", keyType: "RSA", fingerprint: "f")).prompt(isRetry: false) == nil)
    }

    @Test func secretsAreMarked() {
        #expect(AuthPrompt.password(user: "u", host: "h", isRetry: false).isSecret)
        #expect(!AuthPrompt.confirm(text: "x").isSecret)
    }
}
