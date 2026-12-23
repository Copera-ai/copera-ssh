import Foundation
@testable import SSHTransport
import Testing

@Suite("PuTTY PPK v2/v3")
struct PPKKeyTests {
    private typealias Support = KeyTestSupport

    static let types: [SSHKeyGenerationType] = [.ed25519, .ecdsaP256, .ecdsaP384, .ecdsaP521, .rsa2048]

    @Test(arguments: types, [2, 3])
    func unencryptedRoundTrip(_ type: SSHKeyGenerationType, version: Int) throws {
        let key = try SSHPrivateKey.generate(type, comment: "ppk test \(version)")
        let parsed = try ParsedPrivateKey.parse(PPKTestBuilder.build(key, version: version))
        #expect(parsed.format == (version == 2 ? .ppk2 : .ppk3))
        #expect(!parsed.isEncrypted)
        #expect(parsed.comment == key.comment)
        #expect(try parsed.decrypt(passphrase: nil) == key)
    }

    @Test(arguments: types, [2, 3])
    func encryptedRoundTrip(_ type: SSHKeyGenerationType, version: Int) throws {
        let key = try SSHPrivateKey.generate(type, comment: "enc")
        let parsed = try ParsedPrivateKey.parse(PPKTestBuilder.build(key, version: version, passphrase: Support.testPassphrase))
        #expect(parsed.isEncrypted)
        #expect(parsed.algorithm == type.algorithm)
        #expect(parsed.fingerprintSHA256 == key.fingerprintSHA256)
        #expect(throws: SSHKeyError.passphraseRequired) { try parsed.decrypt(passphrase: nil) }
        #expect(throws: SSHKeyError.wrongPassphrase) { try parsed.decrypt(passphrase: "wrong passphrase") }
        #expect(try parsed.decrypt(passphrase: Support.testPassphrase) == key)
    }

    @Test(arguments: [("Argon2d", Argon2.Variant.argon2d), ("Argon2i", .argon2i), ("Argon2id", .argon2id)])
    func everyArgon2Flavour(flavour: String, variant: Argon2.Variant) throws {
        let key = try SSHPrivateKey.generate(.ed25519)
        var settings = PPKTestBuilder.Argon2Settings()
        settings.flavour = flavour
        settings.variant = variant
        settings.lanes = 2
        let text = try PPKTestBuilder.build(key, version: 3, passphrase: "p", argon2: settings)
        #expect(try ParsedPrivateKey.parse(text).decrypt(passphrase: "p") == key)
    }

    @Test func tamperedUnencryptedFileFailsIntegrity() throws {
        let key = try SSHPrivateKey.generate(.ecdsaP256, comment: "original")
        for version in [2, 3] {
            let text = try PPKTestBuilder.build(key, version: version).replacingOccurrences(of: "Comment: original", with: "Comment: changed")
            #expect(throws: SSHKeyError.integrityCheckFailed) { try ParsedPrivateKey.parse(text) }
        }
    }

    /// PPK → OpenSSH text (what the vault stores) → ssh-keygen agrees on the public key.
    @Test func convertedToOpenSSHLoadsInSSHKeygen() throws {
        let dir = try Support.makeTempDirectory()
        defer { Support.cleanup(dir) }
        let key = try SSHPrivateKey.generate(.rsa2048, comment: "from-ppk")
        let imported = try ParsedPrivateKey.parse(PPKTestBuilder.build(key, version: 2, passphrase: "x")).decrypt(passphrase: "x")
        let line = try Support.publicLine(ofPrivateKey: imported.openSSHText(), in: dir)
        #expect(publicKeyCore(line) == publicKeyCore(key.authorizedKeysLine))
    }

    @Test func unsupportedVersionsAndAlgorithms() {
        #expect(throws: SSHKeyError.invalidFormat("PuTTY key file version 1 is not supported (only 2 and 3)")) {
            try ParsedPrivateKey.parse("PuTTY-User-Key-File-1: ssh-rsa\nEncryption: none\n")
        }
        let dss = "PuTTY-User-Key-File-2: ssh-dss\nEncryption: none\nComment: c\nPublic-Lines: 1\nAAAAB3NzaC1kc3M=\n"
            + "Private-Lines: 1\nAAAA\nPrivate-MAC: " + String(repeating: "00", count: 20) + "\n"
        #expect(throws: SSHKeyError.unsupportedAlgorithm("ssh-dss")) { try ParsedPrivateKey.parse(dss) }
    }

    @Test func hostileArgon2ParametersAreTyped() throws {
        let key = try SSHPrivateKey.generate(.ed25519)
        let text = try PPKTestBuilder.build(key, version: 3, passphrase: "p")
            .replacingOccurrences(of: "Argon2-Memory: 64", with: "Argon2-Memory: 99999999")
        #expect(throws: SSHKeyError.unsupportedPPKv3Encryption) { try ParsedPrivateKey.parse(text).decrypt(passphrase: "p") }
    }

    /// Each setting within its own bound, both together minutes of work.
    @Test func argon2WorkIsBounded() throws {
        let key = try SSHPrivateKey.generate(.ed25519)
        let text = try PPKTestBuilder.build(key, version: 3, passphrase: "p")
            .replacingOccurrences(of: "Argon2-Memory: 64", with: "Argon2-Memory: 8192")
            .replacingOccurrences(of: "Argon2-Passes: 2", with: "Argon2-Passes: 1000")
        #expect(throws: SSHKeyError.unsupportedPPKv3Encryption) { try ParsedPrivateKey.parse(text).decrypt(passphrase: "p") }
    }

    // MARK: - Fixed fixtures

    // TEST-ONLY KEY, not used anywhere. Provenance: `PPKTestBuilder` (written from the PuTTY manual,
    // appendix C) on the Ed25519 seed 0x00…0x1f, comment "termio-fixture", passphrase "termio-fixture",
    // padding 0xA0…, Argon2id m=64 KiB t=2 p=1 salt 0x00…0x0f. Regenerated by `fixturesAreReproducible`.
    static let fixtureSeed: [UInt8] = Array(0 ..< 32)
    static let fixturePassphrase = "termio-fixture"
    static let fixtureFingerprint = "SHA256:lbmsoA0yIEcEiVDRnMWuzm+nV+3ZEEpVIURqFoeSspg"
    static let fixtureV2 = """
    PuTTY-User-Key-File-2: ssh-ed25519
    Encryption: aes256-cbc
    Comment: termio-fixture
    Public-Lines: 2
    AAAAC3NzaC1lZDI1NTE5AAAAIAOhB7/zzhC+HXDdGOdLwJln5NYwm6UNXx3chmQS
    VTG4
    Private-Lines: 1
    heF7Jy+lAyIf2/AfGKCNcaLLdhT6RGDwJbL7pvTMjWdPTMscUhc+apgUcJzsflu3
    Private-MAC: 91575a8820f2443ed146ec8c3786e15ddd792603

    """
    static let fixtureV3 = """
    PuTTY-User-Key-File-3: ssh-ed25519
    Encryption: aes256-cbc
    Comment: termio-fixture
    Public-Lines: 2
    AAAAC3NzaC1lZDI1NTE5AAAAIAOhB7/zzhC+HXDdGOdLwJln5NYwm6UNXx3chmQS
    VTG4
    Key-Derivation: Argon2id
    Argon2-Memory: 64
    Argon2-Passes: 2
    Argon2-Parallelism: 1
    Argon2-Salt: 000102030405060708090a0b0c0d0e0f
    Private-Lines: 1
    +/jplYl3LQMhC3zVNggs/+xa1h9lEzS0baUgwvOLEFFb1rx1JpCzELiOFHJHyj8z
    Private-MAC: 7bf63e1d04694a4acb6020b68c7e37e8be3c7a1fff45c949b617d4e91eb52443

    """

    static func fixtureKey() throws -> SSHPrivateKey {
        try SSHPrivateKey(components: .ed25519(seed: fixtureSeed, publicKey: nil), comment: "termio-fixture")
    }

    @Test func fixedFixturesDecrypt() throws {
        // The expected fingerprint is confirmed independently by ssh-keygen on the OpenSSH export.
        let dir = try Support.makeTempDirectory()
        defer { Support.cleanup(dir) }
        try Support.write(try Self.fixtureKey().openSSHText(), "fixture", in: dir)
        #expect(try Support.fingerprint(ofFile: "fixture", in: dir) == Self.fixtureFingerprint)
        for fixture in [Self.fixtureV2, Self.fixtureV3] {
            let parsed = try ParsedPrivateKey.parse(fixture)
            #expect(parsed.fingerprintSHA256 == Self.fixtureFingerprint)
            let key = try parsed.decrypt(passphrase: Self.fixturePassphrase)
            #expect(key.fingerprintSHA256 == Self.fixtureFingerprint)
            #expect(key.comment == "termio-fixture")
            #expect(throws: SSHKeyError.wrongPassphrase) { try parsed.decrypt(passphrase: "termio-fixturf") }
        }
    }

    @Test func fixturesAreReproducible() throws {
        let key = try Self.fixtureKey()
        let padding = [UInt8](repeating: 0xA0, count: 16)
        let v2 = try PPKTestBuilder.build(key, version: 2, passphrase: Self.fixturePassphrase, padding: padding)
        let v3 = try PPKTestBuilder.build(key, version: 3, passphrase: Self.fixturePassphrase, padding: padding)
        #expect(v2 == Self.fixtureV2)
        #expect(v3 == Self.fixtureV3)
    }
}
