import CryptoKit
import Foundation

/// 240-bit recovery key `rk`: `30 bytes ‖ 20-bit checksum` = 52 Crockford base32 chars, shown as
/// 13 groups of 4 joined by `-` (docs/E2E.md §4.2).
public struct RecoveryKey: Sendable, Equatable, CustomStringConvertible {
    public static let byteCount = 30
    public static let characterCount = 52
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ".utf8)

    private let secret: SecretBytes

    public init(bytes: Data) throws {
        secret = try SecretBytes(Primitives.expectLength(bytes, Self.byteCount, "recovery key"))
    }

    public static func generate(using random: some RandomSource = SystemRandom()) -> RecoveryKey {
        // swiftlint:disable:next force_try - 30 bytes by construction
        try! RecoveryKey(bytes: random.bytes(byteCount))
    }

    /// Parses user input (§4.2): ASCII only; uppercases; strips spaces, tabs, CR, LF and `-`;
    /// maps `O→0`, `I→1`, `L→1`. Wrong length or char → `invalidInput`; bad checksum → `checksum`.
    public init(parsing input: String) throws {
        guard input.utf8.allSatisfy({ $0 < 0x80 }) else {
            throw VaultCryptoError.invalidInput("recovery key has invalid characters")
        }
        var values = [UInt8]()
        for char in input.uppercased().utf8 where !Self.isSeparator(char) {
            let mapped: UInt8 = switch char {
            case UInt8(ascii: "O"): UInt8(ascii: "0")
            case UInt8(ascii: "I"), UInt8(ascii: "L"): UInt8(ascii: "1")
            default: char
            }
            guard let value = Self.alphabet.firstIndex(of: mapped) else {
                throw VaultCryptoError.invalidInput("recovery key has invalid characters")
            }
            values.append(UInt8(value))
        }
        guard values.count == Self.characterCount else {
            throw VaultCryptoError.invalidInput("recovery key has the wrong length")
        }
        var bits = BitBuffer()
        for value in values { bits.append(UInt32(value), width: 5) }
        let key = Data((0..<Self.byteCount).map { UInt8(bits.read(at: $0 * 8, width: 8)) })
        guard bits.read(at: Self.byteCount * 8, width: 20) == Self.checksum(key) else { throw VaultCryptoError.checksum }
        secret = SecretBytes(key)
    }

    /// `XXXX-XXXX-…` (13 groups of 4). Show it to the user once; never log it.
    public var encoded: String {
        var bits = BitBuffer()
        for byte in secret.data { bits.append(UInt32(byte), width: 8) }
        bits.append(Self.checksum(secret.data), width: 20)
        var text = ""
        for index in 0..<Self.characterCount {
            if index > 0, index.isMultiple(of: 4) { text.append("-") }
            text.append(Character(UnicodeScalar(Self.alphabet[Int(bits.read(at: index * 5, width: 5))])))
        }
        return text
    }

    /// Raw 30 bytes (vectors and tests only).
    var bytes: Data { secret.data }

    public var description: String { "RecoveryKey(redacted)" }

    /// `recoveryKEK = HKDF(rk, "recovery-kek")`.
    var kek: SymmetricKey { Primitives.hkdf(secret.data, .recoveryKEK) }

    /// `recoveryWrap = seal(recoveryKEK, "mk-recovery", userId, MK)` (61 bytes).
    public func wrap(_ accountKey: AccountKey, userId: ObjectId) throws -> Data {
        try Seal.seal(accountKey.rawBytes, key: kek, label: .mkRecovery, context: userId.bytes)
    }

    func wrap(_ accountKey: AccountKey, userId: ObjectId, nonce: AES.GCM.Nonce) throws -> Data {
        try Seal.seal(accountKey.rawBytes, key: kek, label: .mkRecovery, context: userId.bytes, nonce: nonce)
    }

    /// Opens `recoveryWrap`. `authentication` means "wrong recovery key". Run
    /// ``AccountKey/verify(bundle:userId:)`` on the result before storing it.
    public func unwrap(_ recoveryWrap: Data, userId: ObjectId) throws -> AccountKey {
        try AccountKey(bytes: Seal.open(recoveryWrap, key: kek, label: .mkRecovery, context: userId.bytes))
    }

    /// First 20 bits of `SHA-256(L("recovery-check") ‖ rk)`.
    private static func checksum(_ key: Data) -> UInt32 {
        let hash = Array(Primitives.hash(.recoveryCheck, key))
        return UInt32(hash[0]) << 12 | UInt32(hash[1]) << 4 | UInt32(hash[2]) >> 4
    }

    private static func isSeparator(_ char: UInt8) -> Bool {
        char == UInt8(ascii: "-") || char == 0x20 || char == 0x09 || char == 0x0A || char == 0x0D
    }
}

/// MSB-first bit buffer for the base32 codec.
private struct BitBuffer {
    private var bits: [Bool] = []

    mutating func append(_ value: UInt32, width: Int) {
        for shift in stride(from: width - 1, through: 0, by: -1) { bits.append(value >> UInt32(shift) & 1 == 1) }
    }

    func read(at offset: Int, width: Int) -> UInt32 {
        bits[offset..<(offset + width)].reduce(0) { $0 << 1 | ($1 ? 1 : 0) }
    }
}
