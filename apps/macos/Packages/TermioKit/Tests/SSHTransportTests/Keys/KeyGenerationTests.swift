import Foundation
@testable import SSHTransport
import Testing

@Suite("Key generation, export and fingerprints")
struct KeyGenerationTests {
    private typealias Support = KeyTestSupport

    @Test(arguments: SSHKeyGenerationType.allCases)
    func generatedKeyRoundTripsAndMatchesSSHKeygen(_ type: SSHKeyGenerationType) throws {
        let dir = try Support.makeTempDirectory()
        defer { Support.cleanup(dir) }
        let key = try SSHPrivateKey.generate(type, comment: "gen@termio")
        #expect(key.algorithm == type.algorithm)
        #expect(key.authorizedKeysLine.hasPrefix(type.algorithm.rawValue + " "))
        #expect(key.authorizedKeysLine.hasSuffix(" gen@termio"))

        let text = try key.openSSHText()
        try Support.write(text, "gen", in: dir)
        #expect(try Support.fingerprint(ofFile: "gen", in: dir) == key.fingerprintSHA256)
        #expect(try Support.fingerprint(ofFile: "gen", in: dir, hash: "md5") == key.fingerprintMD5)
        #expect(try Support.publicLine(ofPrivateKey: text, in: dir) == key.authorizedKeysLine)
        #expect(try ParsedPrivateKey.parse(text).decrypt(passphrase: nil) == key)

        if case .rsa4096 = type {
            let bits = try Support.run(Support.sshKeygen, ["-l", "-f", "gen"], in: dir).stdout
            #expect(bits.hasPrefix("4096 "))
        }
    }

    @Test(arguments: SSHKeyGenerationType.allCases)
    func encryptedExportRoundTrip(_ type: SSHKeyGenerationType) throws {
        let key = try SSHPrivateKey.generate(type)
        let text = try OpenSSHKeyFormat.export(key, passphrase: "pp", rounds: 1)
        let parsed = try ParsedPrivateKey.parse(text)
        #expect(parsed.isEncrypted)
        #expect(parsed.fingerprintSHA256 == key.fingerprintSHA256)
        #expect(try parsed.decrypt(passphrase: "pp") == key)
    }

    @Test func generatedKeysAreUnique() throws {
        let first = try SSHPrivateKey.generate(.ed25519)
        let second = try SSHPrivateKey.generate(.ed25519)
        #expect(first.publicKeyBlob != second.publicKeyBlob)
    }

    @Test(arguments: SSHKeyGenerationType.allCases)
    func fingerprintShapes(_ type: SSHKeyGenerationType) throws {
        let key = try SSHPrivateKey.generate(type)
        #expect(key.fingerprintSHA256.hasPrefix("SHA256:"))
        #expect(key.fingerprintSHA256.count == 7 + 43)
        #expect(!key.fingerprintSHA256.contains("="))
        #expect(key.fingerprintMD5.hasPrefix("MD5:"))
        #expect(key.fingerprintMD5.split(separator: ":").count == 17)
    }

    @Test func emptyCommentHasNoTrailingSpace() throws {
        let key = try SSHPrivateKey.generate(.ecdsaP256)
        #expect(key.authorizedKeysLine.split(separator: " ").count == 2)
    }
}
