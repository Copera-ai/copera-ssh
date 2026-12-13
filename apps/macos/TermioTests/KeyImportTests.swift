import Foundation
import SSHTransport
import TermioCore
import Testing

/// Every key here is generated during the test run; passphrases are throwaway test values.
@Suite struct KeyImportTests {
    private let vault = VaultID.random()

    @Test func plainPasteBecomesAnOpenSSHItem() throws {
        let key = try SSHPrivateKey.generate(.ed25519, comment: "test")
        let parsed = try KeyImport.parse(text: key.openSSHText())
        #expect(!parsed.isEncrypted)
        let material = try KeyImport.material(from: parsed, passphrase: nil)
        let item = KeyImport.item(material, label: "  ", vault: vault, passphrase: nil, savePassphrase: true)
        #expect(item.label == "Key")
        #expect(item.keyType == "ssh-ed25519")
        #expect(item.privateKey.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----"))
        #expect(item.publicKey == key.authorizedKeysLine)
        #expect(item.passphrase == nil)
        #expect(KeyImport.isEncrypted(item) == false)
        #expect(KeyImport.fingerprint(ofPublicKey: item.publicKey) == key.fingerprintSHA256)
    }

    @Test func encryptedImportStaysEncrypted() throws {
        let key = try SSHPrivateKey.generate(.ecdsaP256, comment: "")
        let data = Data(try key.openSSHText(passphrase: "test-pass").utf8)
        let parsed = try KeyImport.parse(data: data)
        #expect(parsed.isEncrypted)
        #expect(throws: SSHKeyError.wrongPassphrase) { try KeyImport.material(from: parsed, passphrase: "nope") }
        let material = try KeyImport.material(from: parsed, passphrase: "test-pass")
        let saved = KeyImport.item(material, label: "ci", vault: vault, passphrase: "test-pass", savePassphrase: true)
        let unsaved = KeyImport.item(material, label: "ci", vault: vault, passphrase: "test-pass", savePassphrase: false)
        #expect(saved.passphrase == "test-pass")
        #expect(unsaved.passphrase == nil)
        #expect(saved.keyType == "ecdsa-sha2-nistp256")
        #expect(KeyImport.isEncrypted(saved) == true)
        try KeyImport.verify(saved, passphrase: "test-pass")
        #expect(material.fingerprint == key.fingerprintSHA256)
    }

    @Test func generateWithPassphrase() throws {
        let type = KeyImport.generationType(.ecdsa, bits: 384)
        #expect(type == .ecdsaP384)
        let material = try KeyImport.generate(type, comment: "gen", passphrase: "test-pass")
        let item = KeyImport.item(material, label: "gen", vault: vault, passphrase: "test-pass", savePassphrase: false)
        #expect(item.keyType == "ecdsa-sha2-nistp384")
        #expect(KeyImport.isEncrypted(item) == true)
        #expect(throws: SSHKeyError.passphraseRequired) { try KeyImport.verify(item, passphrase: nil) }
    }

    @Test func changeAndRemovePassphrase() throws {
        let material = try KeyImport.generate(.ed25519, comment: "", passphrase: nil)
        let item = KeyImport.item(material, label: "k", vault: vault, passphrase: nil, savePassphrase: false)
        let locked = try KeyImport.changePassphrase(of: item, current: nil, new: "first", save: true)
        #expect(KeyImport.isEncrypted(locked) == true)
        #expect(locked.passphrase == "first")
        #expect(locked.publicKey == item.publicKey)
        #expect(throws: SSHKeyError.wrongPassphrase) { try KeyImport.changePassphrase(of: locked, current: "x", new: nil, save: false) }
        let open = try KeyImport.changePassphrase(of: locked, current: "first", new: "", save: true)
        #expect(KeyImport.isEncrypted(open) == false)
        #expect(open.passphrase == nil)
    }

    @Test func publicKeyPastedInsteadOfPrivate() throws {
        let key = try SSHPrivateKey.generate(.ed25519, comment: "x")
        do {
            _ = try KeyImport.parse(text: key.authorizedKeysLine)
            Issue.record("expected an error")
        } catch {
            #expect(KeyErrorText.message(for: error).hasPrefix("This is a public key"))
        }
    }

    @Test func labelsAndFileNames() {
        #expect(KeyImport.label(fromFileName: "id_ed25519") == "id_ed25519")
        #expect(KeyImport.label(fromFileName: "deploy.pem") == "deploy")
        #expect(KeyImport.label(fromFileName: "work.PPK") == "work")
        #expect(KeyImport.label(fromFileName: "my.server.key") == "my.server")
        #expect(KeyImport.publicKeyFileName(label: "ci runner/key") == "ci_runner_key.pub")
        #expect(KeyImport.publicKeyFileName(label: "..") == "key.pub")
        #expect(KeyImport.sizes(for: .rsa).first == 4096)
        #expect(KeyImport.generationType(.rsa, bits: 2048) == .rsa2048)
        #expect(KeyImport.generationType(.ed25519, bits: 0) == .ed25519)
    }
}

@Suite struct KeyErrorTextTests {
    @Test func everySampleHasText() {
        for (_, error) in KeyErrorText.samples {
            let text = KeyErrorText.message(for: error)
            #expect(!text.isEmpty)
            #expect(text.hasSuffix("."))
        }
    }

    @Test func specificMessages() {
        #expect(KeyErrorText.message(for: .wrongPassphrase) == "Wrong passphrase. Try again.")
        #expect(KeyErrorText.message(for: .unsupportedPPKv3Encryption).contains("puttygen key.ppk -O private-openssh"))
        #expect(KeyErrorText.message(for: .unsupportedAlgorithm("ssh-dss")).hasPrefix("DSA keys"))
        #expect(KeyErrorText.message(for: .unsupportedAlgorithm("sk-ssh-ed25519@openssh.com")).contains("FIDO"))
        #expect(KeyErrorText.message(for: .passphraseRequired).contains("passphrase"))
        #expect(KeyErrorText.message(for: CocoaError(.fileReadNoPermission)) == "The key could not be read or saved.")
    }
}
