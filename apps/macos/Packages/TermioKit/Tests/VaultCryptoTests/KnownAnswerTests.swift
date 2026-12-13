import CryptoKit
import Foundation
import Testing
@testable import VaultCrypto

/// Anchors the primitives to published vectors outside this code base.
@Suite struct KnownAnswerTests {
    private func data(_ hex: String) throws -> Data { try #require(Data(hex: hex)) }

    /// RFC 5869 Appendix A, test cases 1 and 3 (HKDF-SHA256).
    @Test func hkdfRFC5869() throws {
        let case1 = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(repeating: 0x0B, count: 22)),
            salt: try data("000102030405060708090a0b0c"), info: try data("f0f1f2f3f4f5f6f7f8f9"), outputByteCount: 42
        )
        #expect(case1.rawBytes.hexString == "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865")
        let case3 = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(repeating: 0x0B, count: 22)), salt: Data(), info: Data(), outputByteCount: 42
        )
        #expect(case3.rawBytes.hexString == "8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8")
    }

    /// §2: empty salt equals 32 zero bytes, and `Primitives.hkdf` is plain HKDF with `info = L(name)`.
    @Test func hkdfConventions() throws {
        let ikm = SymmetricKey(data: Fixed.mk)
        let info = Data("termio/v1/wrap".utf8)
        let zeroSalt = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: Data(count: 32), info: info, outputByteCount: 32)
        #expect(Primitives.hkdf(ikm, .wrap).rawBytes == zeroSalt.rawBytes)
        #expect(Primitives.label("wrap") == info)
    }

    /// GCM spec (McGrew–Viega) test cases 13, 14 and 16: AES-256.
    @Test func aesGCMSpecVectors() throws {
        let zeroKey = SymmetricKey(data: Data(count: 32))
        let zeroNonce = try AES.GCM.Nonce(data: Data(count: 12))
        let empty = try AES.GCM.seal(Data(), using: zeroKey, nonce: zeroNonce)
        #expect(empty.tag.hexString == "530f8afbc74536b9a963b4f1c4cb738b")
        let block = try AES.GCM.seal(Data(count: 16), using: zeroKey, nonce: zeroNonce)
        #expect(block.ciphertext.hexString == "cea7403d4d606b6e074ec5d3baf39d18")
        #expect(block.tag.hexString == "d0d1c8a799996bf0265b98b5d48ab919")

        let key = SymmetricKey(data: try data("feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308"))
        let plaintext = try data(
            "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39"
        )
        let box = try AES.GCM.seal(
            plaintext, using: key, nonce: AES.GCM.Nonce(data: data("cafebabefacedbaddecaf888")),
            authenticating: data("feedfacedeadbeeffeedfacedeadbeefabaddad2")
        )
        #expect(box.ciphertext.hexString
            == "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662")
        #expect(box.tag.hexString == "76fc6ece0f4e1768cddf8853bb2d551b")
    }

    /// `Seal` is exactly `0x01 ‖ nonce ‖ AES-GCM(ciphertext ‖ tag)` with `AAD = L(label) ‖ context`.
    @Test func sealLayoutMatchesRawGCM() throws {
        let key = SymmetricKey(data: Fixed.vk)
        let nonce = Fixed.gcmNonce(7)
        let blob = try Seal.seal(Data("hello".utf8), key: key, label: .pin, context: Data([1, 2]), nonce: nonce)
        let box = try AES.GCM.seal(Data("hello".utf8), using: key, nonce: nonce, authenticating: Data("termio/v1/pin".utf8) + Data([1, 2]))
        #expect(blob == Data([0x01]) + nonce.data + box.ciphertext + box.tag)
    }

    /// ECDH output is the x-coordinate, symmetric between the two parties.
    @Test func ecdhIsSymmetric() throws {
        let alice = Fixed.privateKey(Fixed.identityOwner)
        let bob = Fixed.privateKey(Fixed.identityInvitee)
        let left = try P256Codec.ecdh(alice, bob.publicKey)
        #expect(left == (try P256Codec.ecdh(bob, alice.publicKey)))
        #expect(left.count == 32)
    }
}
