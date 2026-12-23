import Foundation

/// SFTP v3 packet types (draft-ietf-secsh-filexfer-02).
enum FXP {
    static let initialize: UInt8 = 1
    static let version: UInt8 = 2
    static let open: UInt8 = 3
    static let close: UInt8 = 4
    static let read: UInt8 = 5
    static let write: UInt8 = 6
    static let lstat: UInt8 = 7
    static let fstat: UInt8 = 8
    static let setstat: UInt8 = 9
    static let fsetstat: UInt8 = 10
    static let opendir: UInt8 = 11
    static let readdir: UInt8 = 12
    static let remove: UInt8 = 13
    static let mkdir: UInt8 = 14
    static let rmdir: UInt8 = 15
    static let realpath: UInt8 = 16
    static let stat: UInt8 = 17
    static let rename: UInt8 = 18
    static let readlink: UInt8 = 19
    static let symlink: UInt8 = 20
    static let status: UInt8 = 101
    static let handle: UInt8 = 102
    static let data: UInt8 = 103
    static let name: UInt8 = 104
    static let attrs: UInt8 = 105
    static let extended: UInt8 = 200
    static let extendedReply: UInt8 = 201
}

/// SSH_FXF_* flags for OPEN.
public struct SFTPOpenFlags: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let read = SFTPOpenFlags(rawValue: 0x01)
    public static let write = SFTPOpenFlags(rawValue: 0x02)
    public static let append = SFTPOpenFlags(rawValue: 0x04)
    public static let create = SFTPOpenFlags(rawValue: 0x08)
    public static let truncate = SFTPOpenFlags(rawValue: 0x10)
    public static let exclusive = SFTPOpenFlags(rawValue: 0x20)
}

/// ATTRS: every field is optional on the wire.
public struct SFTPAttributes: Sendable, Equatable {
    public var size: UInt64?
    public var uid: UInt32?
    public var gid: UInt32?
    /// Full st_mode (type + permission bits).
    public var permissions: UInt32?
    public var atime: UInt32?
    public var mtime: UInt32?
    public var extended: [String: String] = [:]

    public init(
        size: UInt64? = nil, uid: UInt32? = nil, gid: UInt32? = nil, permissions: UInt32? = nil,
        atime: UInt32? = nil, mtime: UInt32? = nil
    ) {
        self.size = size
        self.uid = uid
        self.gid = gid
        self.permissions = permissions
        self.atime = atime
        self.mtime = mtime
    }

    public var kind: FileEntry.Kind { FileEntry.kind(forMode: permissions ?? 0) }
    public var isDirectory: Bool { kind == .directory }
    /// The server did not say what this is.
    var hasNoType: Bool { (permissions ?? 0) & FileMode.typeMask == 0 }
    public var modified: Date? { mtime.map { Date(timeIntervalSince1970: TimeInterval($0)) } }
}

/// `limits@openssh.com` reply.
public struct SFTPLimits: Sendable, Equatable {
    public var maxPacket: UInt64
    public var maxRead: UInt64
    public var maxWrite: UInt64
    public var maxOpenHandles: UInt64
}

/// `statvfs@openssh.com` reply (the fields the UI uses).
public struct SFTPFileSystemStats: Sendable, Equatable {
    public var blockSize: UInt64
    public var fragmentSize: UInt64
    public var blocks: UInt64
    public var freeBlocks: UInt64
    public var availableBlocks: UInt64
    public var maxNameLength: UInt64
    public var availableBytes: UInt64 { Self.bytes(availableBlocks, fragmentSize) }
    public var totalBytes: UInt64 { Self.bytes(blocks, fragmentSize) }

    private static func bytes(_ blocks: UInt64, _ size: UInt64) -> UInt64 {
        let (bytes, isTooMuch) = blocks.multipliedReportingOverflow(by: size)
        return isTooMuch ? .max : bytes
    }
}

/// One READDIR name.
public struct SFTPNameEntry: Sendable, Equatable {
    public var name: String
    /// `ls -l` line from the server (owner and group names live here).
    public var longname: String
    public var attributes: SFTPAttributes
}

/// A decoded packet: type byte plus everything after it (request id first, except VERSION).
struct RawPacket: Sendable {
    let type: UInt8
    let payload: [UInt8]

    var requestID: UInt32? {
        guard payload.count >= 4 else { return nil }
        return UInt32(payload[0]) << 24 | UInt32(payload[1]) << 16 | UInt32(payload[2]) << 8 | UInt32(payload[3])
    }
}

/// Builds `uint32 length | byte type | uint32 id | payload`. The client patches in the id.
struct PacketWriter {
    var bytes: [UInt8]

    init(type: UInt8, capacity: Int = 128) {
        bytes = []
        bytes.reserveCapacity(capacity + 9)
        bytes.append(contentsOf: [0, 0, 0, 0, type, 0, 0, 0, 0])
    }

    /// For packets without a request id (INIT, and replies written by test servers).
    init(rawType type: UInt8) {
        bytes = [0, 0, 0, 0, type]
    }

    mutating func u8(_ value: UInt8) { bytes.append(value) }
    mutating func u32(_ value: UInt32) {
        bytes.append(contentsOf: [
            UInt8(value >> 24), UInt8(truncatingIfNeeded: value >> 16),
            UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value),
        ])
    }

    mutating func u64(_ value: UInt64) {
        u32(UInt32(value >> 32))
        u32(UInt32(truncatingIfNeeded: value))
    }

    mutating func string(_ value: String) { string(Array(value.utf8)) }
    mutating func string(_ value: some Collection<UInt8>) {
        u32(UInt32(value.count))
        bytes.append(contentsOf: value)
    }

    mutating func attrs(_ attrs: SFTPAttributes) {
        var flags: UInt32 = 0
        if attrs.size != nil { flags |= 0x1 }
        if attrs.uid != nil, attrs.gid != nil { flags |= 0x2 }
        if attrs.permissions != nil { flags |= 0x4 }
        if attrs.atime != nil, attrs.mtime != nil { flags |= 0x8 }
        u32(flags)
        if let size = attrs.size { u64(size) }
        if let uid = attrs.uid, let gid = attrs.gid { u32(uid); u32(gid) }
        if let perms = attrs.permissions { u32(perms) }
        if let atime = attrs.atime, let mtime = attrs.mtime { u32(atime); u32(mtime) }
    }

    consuming func finish() -> [UInt8] {
        let len = UInt32(bytes.count - 4)
        bytes[0] = UInt8(len >> 24)
        bytes[1] = UInt8(truncatingIfNeeded: len >> 16)
        bytes[2] = UInt8(truncatingIfNeeded: len >> 8)
        bytes[3] = UInt8(truncatingIfNeeded: len)
        return bytes
    }
}

struct ByteReader {
    let buf: [UInt8]
    var pos: Int

    init(_ buf: [UInt8], at pos: Int = 0) {
        self.buf = buf
        self.pos = pos
    }

    var remaining: Int { buf.count - pos }

    mutating func u8() throws -> UInt8 {
        guard remaining >= 1 else { throw SFTPError.badMessage("short u8") }
        defer { pos += 1 }
        return buf[pos]
    }

    mutating func u32() throws -> UInt32 {
        guard remaining >= 4 else { throw SFTPError.badMessage("short u32") }
        defer { pos += 4 }
        return UInt32(buf[pos]) << 24 | UInt32(buf[pos + 1]) << 16 | UInt32(buf[pos + 2]) << 8 | UInt32(buf[pos + 3])
    }

    mutating func u64() throws -> UInt64 { try UInt64(u32()) << 32 | UInt64(u32()) }

    mutating func bytes() throws -> ArraySlice<UInt8> {
        let count = Int(try u32())
        guard remaining >= count else { throw SFTPError.badMessage("short string (\(count) bytes)") }
        defer { pos += count }
        return buf[pos ..< pos + count]
    }

    /// Lossy on purpose: a non-UTF-8 file name still lists (with U+FFFD) instead of failing.
    mutating func string() throws -> String {
        String(decoding: try bytes(), as: UTF8.self) // swiftlint:disable:this optional_data_string_conversion
    }

    mutating func attrs() throws -> SFTPAttributes {
        var attrs = SFTPAttributes()
        let flags = try u32()
        if flags & 0x1 != 0 { attrs.size = try u64() }
        if flags & 0x2 != 0 { attrs.uid = try u32(); attrs.gid = try u32() }
        if flags & 0x4 != 0 { attrs.permissions = try u32() }
        if flags & 0x8 != 0 { attrs.atime = try u32(); attrs.mtime = try u32() }
        if flags & 0x8000_0000 != 0 {
            for _ in 0 ..< (try u32()) { attrs.extended[try string()] = try string() }
        }
        return attrs
    }
}

/// Splits a byte stream into packets. Rejects lengths outside 1...maxPacket.
struct PacketFramer {
    static let maxPacket = 1 << 20
    private var buffer: [UInt8] = []
    private var start = 0

    mutating func append(_ chunk: [UInt8]) throws -> [RawPacket] {
        if buffer.isEmpty, start == 0 { buffer = chunk } else { buffer.append(contentsOf: chunk) }
        var out: [RawPacket] = []
        while buffer.count - start >= 4 {
            let len = Int(UInt32(buffer[start]) << 24 | UInt32(buffer[start + 1]) << 16
                | UInt32(buffer[start + 2]) << 8 | UInt32(buffer[start + 3]))
            guard len >= 1, len <= Self.maxPacket else { throw SFTPError.badMessage("packet length \(len)") }
            guard buffer.count - start - 4 >= len else { break }
            out.append(RawPacket(type: buffer[start + 4], payload: Array(buffer[start + 5 ..< start + 4 + len])))
            start += 4 + len
        }
        if start == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            start = 0
        } else if start > 1 << 18 {
            buffer.removeFirst(start)
            start = 0
        }
        return out
    }
}
