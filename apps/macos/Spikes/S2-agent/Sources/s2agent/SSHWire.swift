// SSH wire encoding (RFC 4251 §5): uint32 big-endian, string = uint32 len + bytes.
// mpint values are carried as their already-encoded string payload.

struct WireError: Error, CustomStringConvertible {
    let description: String
}

struct SSHReader {
    private let bytes: [UInt8]
    private(set) var offset = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var remaining: Int { bytes.count - offset }
    var isAtEnd: Bool { offset == bytes.count }

    mutating func u8() throws -> UInt8 {
        guard remaining >= 1 else { throw WireError(description: "truncated u8") }
        defer { offset += 1 }
        return bytes[offset]
    }

    mutating func u32() throws -> UInt32 {
        let raw = try take(4)
        return raw.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    mutating func take(_ count: Int) throws -> [UInt8] {
        guard count >= 0, remaining >= count else { throw WireError(description: "truncated (\(count) bytes)") }
        defer { offset += count }
        return Array(bytes[offset ..< offset + count])
    }

    mutating func string() throws -> [UInt8] {
        let len = try u32()
        guard len <= 1 << 20 else { throw WireError(description: "string too long (\(len))") }
        return try take(Int(len))
    }

    mutating func text() throws -> String {
        String(decoding: try string(), as: UTF8.self)
    }

    mutating func rest() -> [UInt8] {
        defer { offset = bytes.count }
        return Array(bytes[offset...])
    }
}

struct SSHWriter {
    private(set) var bytes: [UInt8] = []

    mutating func u8(_ value: UInt8) { bytes.append(value) }

    mutating func u32(_ value: UInt32) {
        bytes += [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
    }

    mutating func string(_ value: [UInt8]) {
        u32(UInt32(value.count))
        bytes += value
    }

    mutating func string(_ value: String) { string(Array(value.utf8)) }

    /// Best-effort wipe of the buffer (Swift arrays may have been copied before; see report).
    mutating func wipe() {
        for index in bytes.indices { bytes[index] = 0 }
        bytes.removeAll()
    }
}
