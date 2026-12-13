import Foundation

// SSH wire encoding (RFC 4251 §5): uint32 big-endian, string = uint32 length ‖ bytes,
// mpint = string holding a big-endian two's-complement integer (we only handle non-negatives).
// Adapted from the S2 spike (apps/macos/Spikes/S2-agent).

struct SSHWireReader {
    private let bytes: [UInt8]
    private(set) var offset = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var remaining: Int { bytes.count - offset }
    var isAtEnd: Bool { offset == bytes.count }

    mutating func u8() throws -> UInt8 {
        try take(1)[0]
    }

    mutating func u32() throws -> UInt32 {
        try take(4).reduce(0) { ($0 << 8) | UInt32($1) }
    }

    mutating func take(_ count: Int) throws -> [UInt8] {
        guard count >= 0, remaining >= count else { throw SSHKeyError.invalidFormat("truncated data") }
        defer { offset += count }
        return Array(bytes[offset ..< offset + count])
    }

    mutating func string() throws -> [UInt8] {
        let length = try u32()
        guard length <= 1 << 24 else { throw SSHKeyError.invalidFormat("field too long") }
        return try take(Int(length))
    }

    /// Free text (comments): invalid UTF-8 is replaced rather than rejected.
    mutating func lenientText() throws -> String {
        let raw = try string()
        // swiftlint:disable:next optional_data_string_conversion
        return String(decoding: raw, as: UTF8.self)
    }

    mutating func text() throws -> String {
        let raw = try string()
        guard let value = String(bytes: raw, encoding: .utf8) else { throw SSHKeyError.invalidFormat("text field is not UTF-8") }
        return value
    }

    /// Reads an mpint and returns its unsigned magnitude without leading zeros (rejects negatives).
    mutating func mpint() throws -> [UInt8] {
        let raw = try string()
        if let first = raw.first, first & 0x80 != 0 { throw SSHKeyError.invalidFormat("negative mpint") }
        return Array(raw.drop { $0 == 0 })
    }

    mutating func rest() -> [UInt8] {
        defer { offset = bytes.count }
        return Array(bytes[offset...])
    }
}

struct SSHWireWriter {
    private(set) var bytes: [UInt8] = []

    mutating func u8(_ value: UInt8) { bytes.append(value) }

    mutating func u32(_ value: UInt32) {
        bytes += bigEndianBytes(value)
    }

    mutating func string(_ value: some Collection<UInt8>) {
        u32(UInt32(value.count))
        bytes += value
    }

    mutating func string(_ value: String) { string(Array(value.utf8)) }

    /// Writes an unsigned magnitude as an mpint (minimal, with a 0x00 prefix when the top bit is set).
    mutating func mpint(_ magnitude: [UInt8]) {
        string(mpintPayload(magnitude))
    }

    mutating func raw(_ value: some Collection<UInt8>) { bytes += value }

    /// Hands the bytes over and leaves the writer empty.
    mutating func take() -> [UInt8] {
        defer { bytes = [] }
        return bytes
    }

    mutating func wipe() { bytes.wipe() }
}

/// Minimal mpint payload for an unsigned big-endian magnitude.
func mpintPayload(_ magnitude: [UInt8]) -> [UInt8] {
    let trimmed = Array(magnitude.drop { $0 == 0 })
    guard let first = trimmed.first else { return [] }
    return first & 0x80 != 0 ? [0] + trimmed : trimmed
}

/// Left-pads (or strips leading zeros from) a big-endian magnitude to exactly `size` bytes.
func fixedWidth(_ magnitude: [UInt8], size: Int) throws -> [UInt8] {
    let trimmed = Array(magnitude.drop { $0 == 0 })
    guard trimmed.count <= size else { throw SSHKeyError.invalidKey("integer too large") }
    return [UInt8](repeating: 0, count: size - trimmed.count) + trimmed
}

func bigEndianBytes(_ value: UInt32) -> [UInt8] {
    let b0 = UInt8(truncatingIfNeeded: value >> 24)
    let b1 = UInt8(truncatingIfNeeded: value >> 16)
    let b2 = UInt8(truncatingIfNeeded: value >> 8)
    let b3 = UInt8(truncatingIfNeeded: value)
    return [b0, b1, b2, b3]
}
