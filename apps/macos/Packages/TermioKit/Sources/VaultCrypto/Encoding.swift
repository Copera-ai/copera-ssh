import Foundation

/// A MongoDB ObjectId: 24 lowercase hex chars in JSON, 12 raw bytes in crypto contexts (§2).
public struct ObjectId: Hashable, Sendable, CustomStringConvertible, Codable {
    public static let byteCount = 12
    /// The 12 raw bytes.
    public let bytes: Data

    /// Strict: exactly 24 **lowercase** hex chars (the canonical JSON form).
    public init(_ string: String) throws {
        guard string.utf8.count == 24, string.utf8.allSatisfy(\.isLowercaseHexDigit), let bytes = Data(hex: string) else {
            throw VaultCryptoError.invalidInput("invalid ObjectId")
        }
        self.bytes = bytes
    }

    public init(bytes: Data) throws {
        self.bytes = try Primitives.expectLength(Data(bytes), Self.byteCount, "ObjectId")
    }

    /// A standard ObjectId (§6.3, §13): 4-byte big-endian seconds, then 8 random bytes.
    public static func generate(date: Date = Date(), using random: some RandomSource = SystemRandom()) -> ObjectId {
        let seconds = UInt32(clamping: Int64(date.timeIntervalSince1970))
        // swiftlint:disable:next force_try - 4 + 8 bytes is always 12
        return try! ObjectId(bytes: Primitives.u32be(seconds) + random.bytes(8))
    }

    public var string: String { bytes.hexString }
    public var description: String { string }

    public init(from decoder: any Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(string)
    }
}

/// An item id: 16 random bytes, 22 canonical base64url chars in JSON (§8.1).
public struct ItemId: Hashable, Sendable, CustomStringConvertible, Codable {
    public static let byteCount = 16
    public let bytes: Data

    public init(_ string: String) throws {
        guard string.utf8.count == 22, let bytes = Data(base64URL: string), bytes.count == Self.byteCount else {
            throw VaultCryptoError.invalidInput("invalid item id")
        }
        self.bytes = bytes
    }

    public init(bytes: Data) throws {
        self.bytes = try Primitives.expectLength(Data(bytes), Self.byteCount, "item id")
    }

    public static func generate(using random: some RandomSource = SystemRandom()) -> ItemId {
        // swiftlint:disable:next force_try - 16 bytes by construction
        try! ItemId(bytes: random.bytes(byteCount))
    }

    public var string: String { bytes.base64URLString }
    public var description: String { string }

    public init(from decoder: any Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(string)
    }
}

public extension Data {
    /// Canonical base64url without padding (the JSON encoding of every binary value, §2).
    var base64URLString: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Strict canonical base64url: URL alphabet only, no `=`, unused trailing bits zero
    /// (re-encoding reproduces the input). `nil` otherwise.
    init?(base64URL text: String) {
        guard text.utf8.count % 4 != 1, text.utf8.allSatisfy(\.isBase64URLCharacter) else { return nil }
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: base64), data.base64URLString == text else { return nil }
        self = data
    }

    /// Lowercase hex.
    var hexString: String {
        let digits = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(count * 2)
        for byte in self {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0F)])
        }
        return String(bytes: out, encoding: .ascii) ?? ""
    }

    /// Hex (either case); `nil` on odd length or a non-hex char.
    init?(hex: String) {
        let utf8 = Array(hex.utf8)
        guard utf8.count.isMultiple(of: 2) else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(utf8.count / 2)
        for index in stride(from: 0, to: utf8.count, by: 2) {
            guard let high = utf8[index].hexValue, let low = utf8[index + 1].hexValue else { return nil }
            bytes.append(high << 4 | low)
        }
        self.init(bytes)
    }
}

extension UInt8 {
    var hexValue: UInt8? {
        switch self {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): self - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): self - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): self - UInt8(ascii: "A") + 10
        default: nil
        }
    }

    var isLowercaseHexDigit: Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(self) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(self)
    }

    var isBase64URLCharacter: Bool {
        switch self {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
             UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"):
            true
        default:
            false
        }
    }
}
