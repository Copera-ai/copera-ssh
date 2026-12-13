import Foundation

/// Item id: 16 random bytes, carried in JSON as 22 base64url characters without padding
/// (`docs/E2E.md` §8.1). Generated on the client, so offline creation needs no round trip.
public struct ItemID: Hashable, Sendable, Comparable, CustomStringConvertible {
    public static let byteCount = 16

    /// The raw 16 bytes (the sealing context uses these, never the string form).
    public let bytes: [UInt8]

    public init?(bytes: [UInt8]) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = bytes
    }

    /// Parses the canonical 22-character base64url form; anything else is rejected.
    public init?(string: String) {
        guard string.count == 22, let decoded = Base64URL.decode(string), decoded.count == Self.byteCount,
              Base64URL.encode(decoded) == string
        else { return nil }
        bytes = decoded
    }

    public static func random() -> ItemID {
        var generator = SystemRandomNumberGenerator()
        let raw = (0..<byteCount).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return ItemID(bytes: raw)!  // swiftlint:disable:this force_unwrapping
    }

    public var string: String { Base64URL.encode(bytes) }
    public var description: String { string }

    public static func < (lhs: ItemID, rhs: ItemID) -> Bool { lhs.bytes.lexicographicallyPrecedes(rhs.bytes) }
}

extension ItemID: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let value = ItemID(string: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "malformed item id")
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(string)
    }
}

/// Vault id: the server's 12-byte ObjectId as 24 lowercase hex characters. A local vault created
/// before sign-in gets a random id in the same shape.
public struct VaultID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init?(_ rawValue: String) {
        let lower = rawValue.lowercased()
        guard lower.count == 24, lower.allSatisfy(\.isHexDigit) else { return nil }
        self.rawValue = lower
    }

    public static func random() -> VaultID {
        var generator = SystemRandomNumberGenerator()
        let hex = (0..<12).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }
        return VaultID(hex.joined())!  // swiftlint:disable:this force_unwrapping
    }

    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let value = VaultID(try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "malformed vault id")
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Canonical base64url without padding (`docs/E2E.md` §2).
public enum Base64URL {
    public static func encode(_ bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ string: String) -> [UInt8]? {
        guard string.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        var base64 = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return [UInt8](data)
    }
}
