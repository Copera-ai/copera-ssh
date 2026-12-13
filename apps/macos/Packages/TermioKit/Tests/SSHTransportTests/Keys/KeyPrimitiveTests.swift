import CryptoKit
import Foundation
@testable import SSHTransport
import Testing

@Suite("Key primitives (known answers)")
struct KeyPrimitiveTests {
    private typealias Support = KeyTestSupport

    // Eric Young's Blowfish ECB vectors (the ones distributed with the reference implementation).
    @Test(arguments: [
        ("0000000000000000", "0000000000000000", "4EF997456198DD78"),
        ("FFFFFFFFFFFFFFFF", "FFFFFFFFFFFFFFFF", "51866FD5B85ECB8A"),
        ("3000000000000000", "1000000000000001", "7D856F9A613063F2"),
        ("0123456789ABCDEF", "1111111111111111", "61F9C3802281B096"),
    ])
    func blowfishECB(key: String, plaintext: String, ciphertext: String) {
        let cipher = Blowfish(key: Support.hex(key))
        #expect(cipher.encryptBlock(Support.hex(plaintext)) == Support.hex(ciphertext))
    }

    // Expected values computed with Python's hashlib.blake2b (independent implementation).
    @Test func blake2b() {
        #expect(Support.hexString(Blake2b.hash(Array("abc".utf8))) ==
            "ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d17d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923")
        #expect(Support.hexString(Blake2b.hash([])) ==
            "786a02f742015903c6c6fd852552d272912f4740e15847618a86e217f71f5419d25e1031afee585313896444934eb04b903a685b1448b755d56f701afe9be2ce")
        let long = Array((0 ..< 3).flatMap { _ in (0 ... 255).map(UInt8.init) })
        #expect(Support.hexString(Blake2b.hash(long, outputLength: 32)) == "b8007121274217790e2923e0ad7027986e5a99d5531ef6ae7d294140fc81615d")
        #expect(Support.hexString(Blake2b.hash((0 ..< 128).map(UInt8.init))) ==
            "2319e3789c47e2daa5fe807f61bec2a1a6537fa03f19ff32e87eecbfd64b7e0e8ccff439ac333b040f19b0c4ddd11a61e24ac1fe0f10a039806c5dcc0da3d115")
    }

    // RFC 9106 §5 test vectors.
    @Test(arguments: [
        (Argon2.Variant.argon2d, "512b391b6f1162975371d30919734294f868e3be3984f3c1a13a4db9fabe4acb"),
        (Argon2.Variant.argon2i, "c814d9d1dc7f37aa13f0d77f2494bda1c8de6b016dd388d29952a4c4672b6ce8"),
        (Argon2.Variant.argon2id, "0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659"),
    ])
    func argon2RFC9106(variant: Argon2.Variant, tag: String) throws {
        let parameters = Argon2.Parameters(variant: variant, memoryKiB: 32, passes: 3, lanes: 4, tagLength: 32)
        let output = try Argon2.hash(password: [UInt8](repeating: 1, count: 32), salt: [UInt8](repeating: 2, count: 16),
                                     secret: [UInt8](repeating: 3, count: 8), associatedData: [UInt8](repeating: 4, count: 12),
                                     parameters: parameters)
        #expect(Support.hexString(output) == tag)
    }

    @Test func argon2RejectsHostileParameters() {
        let huge = Argon2.Parameters(variant: .argon2id, memoryKiB: 1 << 30, passes: 1, lanes: 1, tagLength: 80)
        #expect(throws: SSHKeyError.unsupportedPPKv3Encryption) {
            try Argon2.hash(password: [1], salt: [UInt8](repeating: 0, count: 16), parameters: huge)
        }
    }

    @Test func bcryptPBKDFIsDeterministicAndRejectsBadInput() throws {
        let salt = Array("saltsaltsaltsalt".utf8)
        let first = try BCryptPBKDF.derive(password: Array("password".utf8), salt: salt, rounds: 2, keyLength: 48)
        let second = try BCryptPBKDF.derive(password: Array("password".utf8), salt: salt, rounds: 2, keyLength: 48)
        let other = try BCryptPBKDF.derive(password: Array("passwore".utf8), salt: salt, rounds: 2, keyLength: 48)
        #expect(first == second)
        #expect(first != other)
        #expect(first.count == 48)
        #expect(throws: SSHKeyError.passphraseRequired) { try BCryptPBKDF.derive(password: [], salt: salt, rounds: 2, keyLength: 48) }
        #expect(throws: SSHKeyError.unsupportedCipher("bcrypt rounds 0")) {
            try BCryptPBKDF.derive(password: [1], salt: salt, rounds: 0, keyLength: 48)
        }
    }

    @Test func evpBytesToKeyMatchesDefinition() {
        // D1 = MD5(pass ‖ salt), D2 = MD5(D1 ‖ pass ‖ salt).
        let pass = Array("pw".utf8), salt: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        let d1 = [UInt8](Insecure.MD5.hash(data: pass + salt))
        let d2 = [UInt8](Insecure.MD5.hash(data: d1 + pass + salt))
        #expect(PEMKeyFormat.evpBytesToKey(password: pass, salt: salt, length: 24) == Array((d1 + d2).prefix(24)))
    }

    @Test func rsaMultiply() {
        #expect(RSAComponents.multiply([0xFF, 0xFF], [0xFF, 0xFF]) == [0xFF, 0xFE, 0x00, 0x01])
        #expect(RSAComponents.multiply([0x01, 0x00, 0x00, 0x00, 0x00], [0x02]) == [0x02, 0x00, 0x00, 0x00, 0x00])
        #expect(RSAComponents.bitLength([0x00, 0x01, 0x00]) == 9)
    }

    @Test func secretBytesCompareAndExpose() {
        let one = SecretBytes([1, 2, 3])
        #expect(one == SecretBytes([1, 2, 3]))
        #expect(one != SecretBytes([1, 2, 4]))
        #expect(one.count == 3)
        #expect(one.withUnsafeBytes { Array($0) } == [1, 2, 3])
        #expect(SecretBytes([UInt8]()).bytes.isEmpty)
    }
}
