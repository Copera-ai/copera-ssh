import Foundation

/// SFTP v3 packet types (draft-ietf-secsh-filexfer-02) plus the OpenSSH extended ones.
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

struct OpenFlags: OptionSet, Sendable {
    let rawValue: UInt32
    static let read = OpenFlags(rawValue: 0x01)
    static let write = OpenFlags(rawValue: 0x02)
    static let append = OpenFlags(rawValue: 0x04)
    static let create = OpenFlags(rawValue: 0x08)
    static let truncate = OpenFlags(rawValue: 0x10)
    static let exclusive = OpenFlags(rawValue: 0x20)
}

struct FileAttributes: Sendable, Equatable {
    var size: UInt64?
    var uid: UInt32?
    var gid: UInt32?
    var permissions: UInt32?
    var atime: UInt32?
    var mtime: UInt32?
    var extended: [String: String] = [:]

    var fileType: UInt32 { (permissions ?? 0) & 0o170000 }
    var isDirectory: Bool { fileType == 0o040000 }
    var isRegular: Bool { fileType == 0o100000 }
    var isSymlink: Bool { fileType == 0o120000 }
}

struct DirEntry: Sendable {
    let name: String
    let longname: String
    let attrs: FileAttributes
}

struct SFTPLimits: Sendable {
    let maxPacket: UInt64, maxRead: UInt64, maxWrite: UInt64, maxOpenHandles: UInt64
}

struct StatVFS: Sendable {
    let bsize, frsize, blocks, bfree, bavail, files, ffree, favail, fsid, flag, namemax: UInt64
    var availableBytes: UInt64 { bavail * frsize }
}

enum SFTPError: Error, CustomStringConvertible, Sendable, Equatable {
    /// SSH_FX_* status from the server. 1 EOF, 2 NO_SUCH_FILE, 3 PERMISSION_DENIED, 4 FAILURE,
    /// 5 BAD_MESSAGE, 6 NO_CONNECTION, 7 CONNECTION_LOST, 8 OP_UNSUPPORTED.
    case status(code: UInt32, message: String)
    case badMessage(String)
    case unexpectedPacket(UInt8)
    /// The ssh process closed stdout (master died, mux socket gone, auth failed...).
    case connectionClosed(exitStatus: Int32?, stderr: String)
    case spawnFailed(Int32)
    case local(String, Int32)
    case unsupported(String)

    var description: String {
        switch self {
        case let .status(code, message): "SSH_FX \(code) (\(Self.statusName(code))): \(message)"
        case let .badMessage(s): "bad message: \(s)"
        case let .unexpectedPacket(t): "unexpected packet type \(t)"
        case let .connectionClosed(code, stderr):
            "connection closed, ssh exit=\(code.map(String.init) ?? "?") stderr=\(stderr.trimmingCharacters(in: .whitespacesAndNewlines).debugDescription)"
        case let .spawnFailed(e): "spawn failed errno=\(e)"
        case let .local(what, e): "\(what): \(String(cString: strerror(e)))"
        case let .unsupported(s): "unsupported: \(s)"
        }
    }

    static func statusName(_ code: UInt32) -> String {
        ["OK", "EOF", "NO_SUCH_FILE", "PERMISSION_DENIED", "FAILURE", "BAD_MESSAGE",
         "NO_CONNECTION", "CONNECTION_LOST", "OP_UNSUPPORTED"][safe: Int(code)] ?? "UNKNOWN"
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// Builds `uint32 length | byte type | uint32 id | payload`. The id is patched in by the channel.
struct PacketWriter {
    var bytes: [UInt8]

    init(type: UInt8, capacity: Int = 128) {
        bytes = []
        bytes.reserveCapacity(capacity + 9)
        bytes.append(contentsOf: [0, 0, 0, 0, type, 0, 0, 0, 0])
    }

    mutating func u8(_ v: UInt8) { bytes.append(v) }
    mutating func u32(_ v: UInt32) {
        bytes.append(contentsOf: [UInt8(v >> 24), UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)])
    }
    mutating func u64(_ v: UInt64) { u32(UInt32(v >> 32)); u32(UInt32(truncatingIfNeeded: v)) }
    mutating func string(_ s: String) { string(Array(s.utf8)) }
    mutating func string(_ b: some Collection<UInt8>) { u32(UInt32(b.count)); bytes.append(contentsOf: b) }

    mutating func attrs(_ a: FileAttributes) {
        var flags: UInt32 = 0
        if a.size != nil { flags |= 0x1 }
        if a.uid != nil, a.gid != nil { flags |= 0x2 }
        if a.permissions != nil { flags |= 0x4 }
        if a.atime != nil, a.mtime != nil { flags |= 0x8 }
        u32(flags)
        if let s = a.size { u64(s) }
        if let u = a.uid, let g = a.gid { u32(u); u32(g) }
        if let p = a.permissions { u32(p) }
        if let at = a.atime, let mt = a.mtime { u32(at); u32(mt) }
    }

    consuming func finish() -> [UInt8] {
        let len = UInt32(bytes.count - 4)
        bytes[0] = UInt8(len >> 24); bytes[1] = UInt8(truncatingIfNeeded: len >> 16)
        bytes[2] = UInt8(truncatingIfNeeded: len >> 8); bytes[3] = UInt8(truncatingIfNeeded: len)
        return bytes
    }
}

struct ByteReader {
    let buf: [UInt8]
    var pos: Int

    init(_ buf: [UInt8], at pos: Int = 0) { self.buf = buf; self.pos = pos }

    var remaining: Int { buf.count - pos }

    mutating func u32() throws -> UInt32 {
        guard remaining >= 4 else { throw SFTPError.badMessage("short u32") }
        defer { pos += 4 }
        return UInt32(buf[pos]) << 24 | UInt32(buf[pos + 1]) << 16 | UInt32(buf[pos + 2]) << 8 | UInt32(buf[pos + 3])
    }

    mutating func u64() throws -> UInt64 { try UInt64(u32()) << 32 | UInt64(u32()) }

    mutating func bytes() throws -> ArraySlice<UInt8> {
        let n = Int(try u32())
        guard remaining >= n else { throw SFTPError.badMessage("short string \(n)") }
        defer { pos += n }
        return buf[pos ..< pos + n]
    }

    mutating func string() throws -> String { String(decoding: try bytes(), as: UTF8.self) }

    mutating func attrs() throws -> FileAttributes {
        var a = FileAttributes()
        let flags = try u32()
        if flags & 0x1 != 0 { a.size = try u64() }
        if flags & 0x2 != 0 { a.uid = try u32(); a.gid = try u32() }
        if flags & 0x4 != 0 { a.permissions = try u32() }
        if flags & 0x8 != 0 { a.atime = try u32(); a.mtime = try u32() }
        if flags & 0x8000_0000 != 0 {
            for _ in 0 ..< (try u32()) { a.extended[try string()] = try string() }
        }
        return a
    }
}
