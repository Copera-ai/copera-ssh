import Foundation
@testable import SSHTransport
import Testing

/// Cross-checks against the system `ssh-keygen`, run at test time in a temp dir.
@Suite("OpenSSH key format vs ssh-keygen")
struct OpenSSHKeyInteropTests {
    private typealias Support = KeyTestSupport

    struct KeygenCase: Sendable, CustomStringConvertible {
        let type: String
        let bits: Int?
        let algorithm: SSHKeyAlgorithm
        var description: String { "\(type)\(bits.map { "-\($0)" } ?? "")" }
    }

    static let cases: [KeygenCase] = [
        KeygenCase(type: "ed25519", bits: nil, algorithm: .ed25519),
        KeygenCase(type: "ecdsa", bits: 256, algorithm: .ecdsaP256),
        KeygenCase(type: "ecdsa", bits: 384, algorithm: .ecdsaP384),
        KeygenCase(type: "ecdsa", bits: 521, algorithm: .ecdsaP521),
        KeygenCase(type: "rsa", bits: 2048, algorithm: .rsa),
    ]

    @Test(arguments: cases)
    func unencryptedKeyMatchesSSHKeygen(_ keygen: KeygenCase) throws {
        let dir = try Support.makeTempDirectory()
        defer { Support.cleanup(dir) }
        let text = try Support.keygen(type: keygen.type, bits: keygen.bits, comment: "unit@test", in: dir)
        let parsed = try ParsedPrivateKey.parse(text)
        #expect(parsed.format == .openSSH)
        #expect(!parsed.isEncrypted)
        #expect(parsed.algorithm == keygen.algorithm)
        let key = try parsed.decrypt(passphrase: nil)
        #expect(key.comment == "unit@test")
        #expect(key.fingerprintSHA256 == (try Support.fingerprint(ofFile: "id", in: dir)))
        #expect(key.fingerprintMD5 == (try Support.fingerprint(ofFile: "id", in: dir, hash: "md5")))
        let publicFile = try String(contentsOf: dir.appendingPathComponent("id.pub"), encoding: .utf8)
        #expect(key.authorizedKeysLine == publicFile.trimmingCharacters(in: .whitespacesAndNewlines))

        // Our unencrypted export is byte-compatible: ssh-keygen reads it back.
        let exported = try key.openSSHText()
        #expect(try publicKeyCore(Support.publicLine(ofPrivateKey: exported, in: dir)) == publicKeyCore(key.authorizedKeysLine))
        #expect(try ParsedPrivateKey.parse(exported).decrypt(passphrase: nil) == key)
    }

    /// Passphrase keys: bcrypt KDF + aes256-ctr (default) and aes256-gcm@openssh.com; rounds kept low for speed.
    @Test(arguments: cases, ["aes256-ctr", "aes256-gcm@openssh.com"])
    func encryptedKeyDecryptsLikeSSHKeygen(_ keygen: KeygenCase, cipher: String) throws {
        let dir = try Support.makeTempDirectory()
        defer { Support.cleanup(dir) }
        let text = try Support.keygen(type: keygen.type, bits: keygen.bits, passphrase: Support.testPassphrase,
                                      extra: ["-a", "2", "-Z", cipher], in: dir)
        let parsed = try ParsedPrivateKey.parse(text)
        #expect(parsed.isEncrypted)
        #expect(parsed.algorithm == keygen.algorithm)
        // The public half is readable before decryption.
        #expect(parsed.fingerprintSHA256 == (try Support.fingerprint(ofFile: "id", in: dir)))
        #expect(throws: SSHKeyError.passphraseRequired) { try parsed.decrypt(passphrase: nil) }
        #expect(throws: SSHKeyError.wrongPassphrase) { try parsed.decrypt(passphrase: "not the passphrase") }
        let key = try parsed.decrypt(passphrase: Support.testPassphrase)
        #expect(key.fingerprintSHA256 == parsed.fingerprintSHA256)
        #expect(key.comment == "termio-test")
    }

    /// The default 16 rounds (what most real keys use), once per run.
    @Test func defaultRoundsEncryptedKey() throws {
        let dir = try Support.makeTempDirectory()
        defer { Support.cleanup(dir) }
        let text = try Support.keygen(type: "ed25519", passphrase: Support.testPassphrase, in: dir)
        let key = try ParsedPrivateKey.parse(text).decrypt(passphrase: Support.testPassphrase)
        #expect(key.fingerprintSHA256 == (try Support.fingerprint(ofFile: "id", in: dir)))
    }

    /// Our encrypted export (bcrypt 16 rounds + aes256-ctr) is accepted by ssh-keygen with the passphrase.
    @Test(arguments: [SSHKeyGenerationType.ed25519, .ecdsaP384, .rsa2048])
    func encryptedExportLoadsInSSHKeygen(_ type: SSHKeyGenerationType) throws {
        let dir = try Support.makeTempDirectory()
        defer { Support.cleanup(dir) }
        let key = try SSHPrivateKey.generate(type, comment: "export@test")
        let text = try key.openSSHText(passphrase: Support.testPassphrase)
        #expect(text.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----\n"))
        #expect(text.split(separator: "\n").dropFirst().dropLast().allSatisfy { $0.count <= 70 })
        let line = try Support.publicLine(ofPrivateKey: text, passphrase: Support.testPassphrase, in: dir)
        #expect(publicKeyCore(line) == publicKeyCore(key.authorizedKeysLine))
        let reparsed = try ParsedPrivateKey.parse(text)
        #expect(reparsed.isEncrypted)
        #expect(try reparsed.decrypt(passphrase: Support.testPassphrase) == key)
        #expect(throws: SSHKeyError.wrongPassphrase) { try reparsed.decrypt(passphrase: "nope") }
    }

    /// ssh-keygen re-encrypting our file keeps the key: proves our container layout is canonical.
    @Test func sshKeygenCanChangeOurPassphrase() throws {
        let dir = try Support.makeTempDirectory()
        defer { Support.cleanup(dir) }
        let key = try SSHPrivateKey.generate(.ecdsaP256, comment: "c")
        try Support.write(try key.openSSHText(passphrase: "first pass"), "ours", in: dir)
        let result = try Support.run(Support.sshKeygen, ["-p", "-a", "2", "-P", "first pass", "-N", "second pass", "-f", "ours"], in: dir)
        #expect(result.status == 0, "\(result.stderr)")
        let text = try String(contentsOf: dir.appendingPathComponent("ours"), encoding: .utf8)
        #expect(try ParsedPrivateKey.parse(text).decrypt(passphrase: "second pass") == key)
    }
}
