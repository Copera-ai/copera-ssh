import Foundation

/// Minimal ASN.1 DER reader for the private-key structures we import (PKCS#1, SEC1, PKCS#8, PBES2).
/// Only single-byte tags and definite lengths; everything else is `invalidFormat`.
struct DERReader {
    enum Tag {
        static let integer: UInt8 = 0x02
        static let bitString: UInt8 = 0x03
        static let octetString: UInt8 = 0x04
        static let null: UInt8 = 0x05
        static let oid: UInt8 = 0x06
        static let sequence: UInt8 = 0x30
    }

    private let bytes: [UInt8]
    private var offset = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var isAtEnd: Bool { offset >= bytes.count }

    /// Tag of the next element, nil at the end.
    var peekTag: UInt8? { isAtEnd ? nil : bytes[offset] }

    mutating func element() throws -> (tag: UInt8, value: [UInt8]) {
        guard offset < bytes.count else { throw Self.error("truncated DER") }
        let tag = bytes[offset]
        guard tag & 0x1F != 0x1F else { throw Self.error("multi-byte DER tag") }
        offset += 1
        guard offset < bytes.count else { throw Self.error("truncated DER") }
        var length = Int(bytes[offset])
        offset += 1
        if length & 0x80 != 0 {
            let lengthBytes = length & 0x7F
            guard (1 ... 4).contains(lengthBytes), offset + lengthBytes <= bytes.count else {
                throw Self.error("bad DER length")
            }
            length = bytes[offset ..< offset + lengthBytes].reduce(0) { ($0 << 8) | Int($1) }
            offset += lengthBytes
        }
        guard length <= bytes.count - offset else { throw Self.error("truncated DER") }
        defer { offset += length }
        return (tag, Array(bytes[offset ..< offset + length]))
    }

    mutating func expect(_ tag: UInt8) throws -> [UInt8] {
        let (found, value) = try element()
        guard found == tag else { throw Self.error("unexpected DER tag") }
        return value
    }

    mutating func sequence() throws -> DERReader { DERReader(try expect(Tag.sequence)) }

    /// Unsigned magnitude of a non-negative INTEGER, without leading zeros.
    mutating func integer() throws -> [UInt8] {
        let value = try expect(Tag.integer)
        guard let first = value.first else { throw Self.error("empty INTEGER") }
        guard first & 0x80 == 0 else { throw Self.error("negative INTEGER") }
        return Array(value.drop { $0 == 0 })
    }

    /// Small INTEGER as Int (versions, iteration counts).
    mutating func smallInteger() throws -> Int {
        let magnitude = try integer()
        guard magnitude.count <= 4 else { throw Self.error("INTEGER too large") }
        return magnitude.reduce(0) { ($0 << 8) | Int($1) }
    }

    mutating func octetString() throws -> [UInt8] { try expect(Tag.octetString) }

    mutating func oid() throws -> String { DERReader.oidString(try expect(Tag.oid)) }

    /// BIT STRING content without the unused-bits byte (must be 0).
    mutating func bitString() throws -> [UInt8] {
        let value = try expect(Tag.bitString)
        guard value.first == 0 else { throw Self.error("unsupported BIT STRING") }
        return Array(value.dropFirst())
    }

    /// Context-specific constructed `[n]` content, if the next element has that tag.
    mutating func optionalExplicit(_ number: UInt8) throws -> DERReader? {
        guard peekTag == 0xA0 | number else { return nil }
        return DERReader(try element().value)
    }

    static func oidString(_ raw: [UInt8]) -> String {
        guard let first = raw.first else { return "" }
        var parts = [String(first / 40), String(first % 40)]
        var value = 0
        for byte in raw.dropFirst() {
            value = (value << 7) | Int(byte & 0x7F)
            if byte & 0x80 == 0 {
                parts.append(String(value))
                value = 0
            }
            if value > 1 << 40 { return "" }
        }
        return parts.joined(separator: ".")
    }

    static func error(_ why: String) -> SSHKeyError { .invalidFormat(why) }
}

/// Object identifiers used by the importers.
enum KeyOID {
    static let rsaEncryption = "1.2.840.113549.1.1.1"
    static let ecPublicKey = "1.2.840.10045.2.1"
    static let ed25519 = "1.3.101.112"
    static let prime256v1 = "1.2.840.10045.3.1.7"
    static let secp384r1 = "1.3.132.0.34"
    static let secp521r1 = "1.3.132.0.35"
    static let pbes2 = "1.2.840.113549.1.5.13"
    static let pbkdf2 = "1.2.840.113549.1.5.12"
    static let hmacSHA1 = "1.2.840.113549.2.7"
    static let hmacSHA224 = "1.2.840.113549.2.8"
    static let hmacSHA256 = "1.2.840.113549.2.9"
    static let hmacSHA384 = "1.2.840.113549.2.10"
    static let hmacSHA512 = "1.2.840.113549.2.11"
    static let aes128CBC = "2.16.840.1.101.3.4.1.2"
    static let aes192CBC = "2.16.840.1.101.3.4.1.22"
    static let aes256CBC = "2.16.840.1.101.3.4.1.42"
    static let desEDE3CBC = "1.2.840.113549.3.7"

    static let primeField = "1.2.840.10045.1.1"

    /// NIST field primes, to recognise explicit (`SpecifiedECDomain`) parameters.
    static func curve(prime: [UInt8]) -> SSHKeyAlgorithm? {
        let p256 = PEMKeyFormat.hexBytes("FFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF")
        let p384 = PEMKeyFormat.hexBytes(
            "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFFFF0000000000000000FFFFFFFF"
        )
        let p521 = [0x01] + [UInt8](repeating: 0xFF, count: 65) // 2^521 - 1
        switch prime {
        case p256: return .ecdsaP256
        case p384: return .ecdsaP384
        case p521: return .ecdsaP521
        default: return nil
        }
    }

    static func curve(_ oid: String) -> SSHKeyAlgorithm? {
        switch oid {
        case prime256v1: .ecdsaP256
        case secp384r1: .ecdsaP384
        case secp521r1: .ecdsaP521
        default: nil
        }
    }
}
