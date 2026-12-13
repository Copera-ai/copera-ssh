import CryptoKit
import Foundation
import Testing
@testable import VaultCrypto

@Suite struct EncodingTests {
    @Test func objectIdIsStrict() throws {
        let id = try ObjectId("65a000000000000000000021")
        #expect(id.bytes.count == 12)
        #expect(id.string == "65a000000000000000000021")
        for bad in ["65A000000000000000000021", "65a00000000000000000002", "65a0000000000000000000210", "65a00000000000000000002g", ""] {
            expectCryptoError("invalid-input", "\(bad)") { _ = try ObjectId(bad) }
        }
        let generated = ObjectId.generate(date: Date(timeIntervalSince1970: 0x65A0_0000), using: SeededRandom(seed: 1))
        #expect(generated.string.hasPrefix("65a00000"))
    }

    @Test func itemIdIsStrict() throws {
        let id = try ItemId("AAECAwQFBgcICQoLDA0ODw")
        #expect(id.bytes == Data(0x00...0x0F))
        // 22 chars encode 132 bits: the last char's low 4 bits must be zero.
        for bad in ["AAECAwQFBgcICQoLDA0ODx", "AAECAwQFBgcICQoLDA0OD", "AAECAwQFBgcICQoLDA0ODw==", "AAECAwQFBgcICQoLDA0OD+", "AAECAwQFBgcICQoLDA0ODw0"] {
            expectCryptoError("invalid-input", "\(bad)") { _ = try ItemId(bad) }
        }
        #expect(ItemId.generate(using: SeededRandom(seed: 2)) != ItemId.generate(using: SeededRandom(seed: 3)))
    }

    @Test func base64URLIsCanonical() {
        for length in 0...40 {
            let data = Data((0..<length).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) })
            let text = data.base64URLString
            #expect(!text.contains("=") && !text.contains("+") && !text.contains("/"))
            #expect(Data(base64URL: text) == data)
        }
        #expect(Data(base64URL: "AB") == nil, "non-zero trailing bits")
        #expect(Data(base64URL: "AA==") == nil)
        #expect(Data(base64URL: "A") == nil)
        #expect(Data(base64URL: "a+") == nil)
    }

    @Test func publicKeysAreValidated() throws {
        let valid = Fixed.publicKey(Fixed.identityOwner)
        #expect(try P256Codec.validatedPublicKey(valid) == valid)
        var offCurve = valid
        offCurve[64] ^= 1
        var wrongPrefix = valid
        wrongPrefix[0] = 0x03
        for bad in [offCurve, wrongPrefix, valid.prefix(64), valid + Data([0]), Data(count: 65)] {
            expectCryptoError("invalid-input") { _ = try P256Codec.publicKey(bad) }
        }
        expectCryptoError("invalid-input") { _ = try P256Codec.privateKey(scalar: Data(count: 32)) }
        expectCryptoError("invalid-input") { _ = try P256Codec.privateKey(scalar: Data(repeating: 0xFF, count: 32)) }
    }

    @Test func keyVersionEncoding() throws {
        #expect(try Primitives.keyVersionBytes(1).hexString == "00000001")
        #expect(try Primitives.keyVersionBytes(2).hexString == "00000002")
        #expect(try Primitives.keyVersionBytes(Int(Int32.max)).hexString == "7fffffff")
        expectCryptoError("invalid-input") { _ = try Primitives.keyVersionBytes(0) }
        expectCryptoError("invalid-input") { _ = try VaultKey(bytes: Fixed.vk, keyVersion: Int(Int32.max) + 1) }
    }

    @Test func sixDigitCodeFormatting() {
        #expect(Primitives.sixDigitCode(Data([0, 0, 0, 7])) == "000 007")
        #expect(Primitives.sixDigitCode(Data([0xFF, 0xFF, 0xFF, 0xFF])) == "967 295")
    }

    @Test func secretsAreRedacted() throws {
        #expect(!String(describing: Fixed.accountKey()).contains(Fixed.mk.hexString))
        #expect(String(describing: try RecoveryKey(bytes: Fixed.rk)) == "RecoveryKey(redacted)")
        #expect(String(describing: SecretBytes(Fixed.mk)) == "SecretBytes(32 bytes, redacted)")
        #expect(SecretBytes(Fixed.mk).data == Fixed.mk)
    }

    @Test func errorCodesMatchTheSpec() {
        let all: [VaultCryptoError] = [
            .invalidInput("x"), .unsupportedFormat, .authentication, .checksum, .commitment, .padding, .untrustedGranter, .staleKeyVersion,
        ]
        #expect(all.map(\.code) == [
            "invalid-input", "unsupported-format", "authentication", "checksum", "commitment", "padding", "untrusted-granter", "stale-key-version",
        ])
    }
}

/// Property-style round trips around the 64-byte padding boundaries.
@Suite struct RoundTripTests {
    static let sizes: [Int] = [0, 1, 2, 58, 59, 60, 61, 62, 63, 64, 65, 123, 124, 125, 188, 1000, 4091, 4092, 4093, 65_531, 65_532]

    @Test(arguments: sizes)
    func paddingRoundTrip(size: Int) throws {
        let content = SeededRandom(seed: UInt8(size % 251)).bytes(size)
        let padded = try ItemPadding.pad(content)
        #expect(padded.count.isMultiple(of: 64))
        #expect(padded.count - (4 + size) < 64)
        #expect(padded.count <= ItemPadding.maxPaddedLength)
        #expect(try ItemPadding.unpad(padded) == content)
    }

    @Test func paddingRejectsMalformed() throws {
        expectCryptoError("padding") { _ = try ItemPadding.pad(Data(count: 65_533)) }
        expectCryptoError("padding") { _ = try ItemPadding.unpad(Data(count: 65_600)) }
        var padded = try ItemPadding.pad(Data("{}".utf8))
        padded[3] = 61
        expectCryptoError("padding") { _ = try ItemPadding.unpad(padded) }
        padded[3] = 60
        #expect(try ItemPadding.unpad(padded).count == 60)
    }

    @Test(arguments: sizes)
    func itemSealRoundTrip(size: Int) throws {
        let cipher = ItemCipher(vaultId: Fixed.vaultId, vaultKey: Fixed.vaultKey())
        let padded = try ItemPadding.pad(SeededRandom(seed: 9).bytes(size))
        let sealed = try cipher.sealPadded(padded, itemId: Fixed.itemId)
        #expect(sealed.blob.count == padded.count + 29)
        #expect((sealed.blob.count - 29).isMultiple(of: 64) && sealed.blob.count >= 93 && sealed.blob.count <= 65_565)
        #expect(try cipher.openPadded(sealed).data == padded)
    }

    @Test func sealUsesFreshNonces() throws {
        let key = SymmetricKey(data: Fixed.vk)
        let first = try Seal.seal(Fixed.mk, key: key, label: .pin, context: Data())
        let second = try Seal.seal(Fixed.mk, key: key, label: .pin, context: Data())
        #expect(first != second)
        #expect(first.count == 61)
        #expect(try Seal.open(first, key: key, label: .pin, context: Data()) == Fixed.mk)
    }

    @Test func everyFlippedBitFailsAuthentication() throws {
        let key = SymmetricKey(data: Fixed.vk)
        let blob = try Seal.seal(Fixed.mk, key: key, label: .item, context: Data([9]), nonce: Fixed.gcmNonce(1))
        for index in 1..<blob.count {
            var tampered = blob
            tampered[index] ^= 0x01
            expectCryptoError("authentication") { _ = try Seal.open(tampered, key: key, label: .item, context: Data([9])) }
        }
    }

    @Test func recoveryKeyRoundTrip() throws {
        let random = SeededRandom(seed: 5)
        for _ in 0..<50 {
            let key = RecoveryKey.generate(using: random)
            #expect(key.encoded.count == 64)
            #expect(try RecoveryKey(parsing: key.encoded) == key)
            #expect(try RecoveryKey(parsing: key.encoded.lowercased()) == key)
        }
    }

    @Test func recoveryKeyDetectsEverySingleCharTypo() throws {
        let encoded = Array(try RecoveryKey(bytes: Fixed.rk).encoded.replacingOccurrences(of: "-", with: ""))
        let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        for index in encoded.indices {
            var typo = encoded
            typo[index] = alphabet[(alphabet.firstIndex(of: typo[index])! + 7) % 32]
            expectCryptoError("checksum", "position \(index)") { _ = try RecoveryKey(parsing: String(typo)) }
        }
    }
}
