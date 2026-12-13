import CryptoKit
import Foundation
import Testing
@testable import VaultCrypto

/// The fixed inputs of docs/vectors/README.md.
enum Fixed {
    static func bytes(_ range: ClosedRange<UInt8>) -> Data { Data(range) }
    static func repeated(_ byte: UInt8, _ count: Int = 32) -> Data { Data(repeating: byte, count: count) }

    static let mk = bytes(0x00...0x1F)
    static let vk = bytes(0x20...0x3F)
    static let vkNext = bytes(0x40...0x5F)
    static let rk = bytes(0x60...0x7D)
    /// Second recovery key: its encoding contains both `0` and `1` (substitution cases) and it
    /// serves as the "wrong recovery key".
    static let rkOther = repeated(0x08, 30)
    /// MK of the invitee account (pins sealed by the invitee).
    static let mkInvitee = bytes(0x80...0x9F)

    static let ownerId = oid("65a000000000000000000001")
    static let inviteeId = oid("65a000000000000000000002")
    static let deviceA = oid("65a000000000000000000011")
    static let deviceD = oid("65a000000000000000000012")
    static let vaultId = oid("65a000000000000000000021")
    static let otherVaultId = oid("65a000000000000000000022")
    static let inviteId = oid("65a000000000000000000031")
    static let requestId = oid("65a000000000000000000041")
    // swiftlint:disable:next force_try
    static let itemId = try! ItemId("AAECAwQFBgcICQoLDA0ODw")
    // swiftlint:disable:next force_try
    static let otherItemId = try! ItemId(bytes: bytes(0xF0...0xFF))

    /// Private scalars (all < the P-256 order).
    static let identityOwner = repeated(0x11)
    static let identityInvitee = repeated(0x22)
    static let deviceKeyA = repeated(0x33)
    static let deviceKeyD = repeated(0x44)
    static let ephemeral1 = repeated(0x51)
    static let ephemeral2 = repeated(0x52)
    static let ephemeral3 = repeated(0x53)
    static let ephemeral4 = repeated(0x54)

    /// Pairing / invitation nonces.
    static let nD = bytes(0xA0...0xBF)
    static let nO = bytes(0xC0...0xDF)
    static let nI = bytes(0xE0...0xFF)

    static func oid(_ text: String) -> ObjectId {
        // swiftlint:disable:next force_try
        try! ObjectId(text)
    }

    static func privateKey(_ scalar: Data) -> P256.KeyAgreement.PrivateKey {
        // swiftlint:disable:next force_try
        try! P256Codec.privateKey(scalar: scalar)
    }

    static func publicKey(_ scalar: Data) -> Data { privateKey(scalar).publicKey.x963Representation }
    static func identity(_ scalar: Data) -> IdentityKey { IdentityKey(privateKey: privateKey(scalar)) }
    static func ephemeral(_ scalar: Data) -> EphemeralKey { EphemeralKey(privateKey: privateKey(scalar)) }
    static func deviceKey(_ scalar: Data) -> DeviceKey { DeviceKey(software: privateKey(scalar)) }
    // swiftlint:disable:next force_try
    static func accountKey(_ bytes: Data = mk) -> AccountKey { try! AccountKey(bytes: bytes) }
    // swiftlint:disable:next force_try
    static func vaultKey(_ bytes: Data = vk, _ version: Int = 1) -> VaultKey { try! VaultKey(bytes: bytes, keyVersion: version) }

    /// GCM nonce number `n` (`00…0n`, 12 bytes).
    static func gcmNonce(_ counter: Int) -> AES.GCM.Nonce {
        // swiftlint:disable:next force_try
        try! AES.GCM.Nonce(data: Data(count: 8) + Primitives.u32be(UInt32(counter)))
    }
}

/// Hands out GCM nonces `…01`, `…02`, … one per seal in a vector file.
final class NonceCounter {
    private(set) var next = 1

    func take() -> AES.GCM.Nonce {
        defer { next += 1 }
        return Fixed.gcmNonce(next)
    }
}

/// Deterministic `RandomSource` for tests: SHA-256 counter stream from a seed.
struct SeededRandom: RandomSource {
    let seed: UInt8
    private let counter = Counter()

    init(seed: UInt8) { self.seed = seed }

    func bytes(_ count: Int) -> Data {
        var out = Data()
        while out.count < count {
            out.append(contentsOf: SHA256.hash(data: Data([seed]) + Primitives.u32be(counter.increment())))
        }
        return out.prefix(count)
    }

    private final class Counter: @unchecked Sendable {
        private var value: UInt32 = 0
        private let lock = NSLock()
        func increment() -> UInt32 { lock.withLock { value += 1; return value } }
    }
}

/// Asserts that `body` throws the spec error with `code`.
func expectCryptoError(_ code: String, _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation, _ body: () throws -> Void) {
    do {
        try body()
        Issue.record("expected \(code), got success. \(comment?.rawValue ?? "")", sourceLocation: sourceLocation)
    } catch let error as VaultCryptoError {
        #expect(error.code == code, comment, sourceLocation: sourceLocation)
    } catch {
        Issue.record("expected \(code), got \(error). \(comment?.rawValue ?? "")", sourceLocation: sourceLocation)
    }
}
