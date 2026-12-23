import Darwin
import Foundation
@testable import SFTPKit
import Synchronization

/// An in-memory SFTP v3 server speaking the wire protocol over a pipe pair, on its own thread.
/// Knobs let tests force short reads, out-of-order replies, injected errors, stalls and drops.
final class FakeSFTPServer: Sendable {
    struct Node: Sendable {
        var kind: FileEntry.Kind
        var data: [UInt8] = []
        var mode: UInt32
        var mtime: UInt32 = 1_700_000_000
        var target: String?
        var uid: UInt32 = 1000
        var gid: UInt32 = 1000
        /// A link that looks like a folder: only READLINK tells, as on Windows.
        var isJunction = false
    }

    struct Config: Sendable {
        var extensions: [(String, String)] = [
            ("posix-rename@openssh.com", "1"), ("statvfs@openssh.com", "2"),
            ("limits@openssh.com", "1"), ("home-directory", "1"), ("fsync@openssh.com", "1"),
        ]
        var limits = SFTPLimits(maxPacket: 262_144, maxRead: 65536, maxWrite: 65536, maxOpenHandles: 64)
        /// DATA replies carry at most this many bytes (short reads).
        var maxReadReply: Int?
        /// Hold replies until this many are queued (or the input goes idle), then send them reversed.
        var reverseBatch: Int?
        /// READs at or beyond this offset are never answered (cancellation tests).
        var stallReadsFrom: UInt64?
        /// WRITEs at or beyond this offset are never answered.
        var stallWritesFrom: UInt64?
        /// WRITEs at or beyond this offset are applied, but their replies wait for `openGate()`.
        var gateWritesFrom: UInt64?
        /// Close the connection after this many requests.
        var dropAfterRequests: Int?
        /// Any request naming this path fails with this status code.
        var failPaths: [String: UInt32] = [:]
        /// Sizes STAT, LSTAT and FSTAT claim for a path, whatever is really there.
        var claimedSizes: [String: UInt64] = [:]
        /// READDIR leaves out the permissions, and so the type, of every entry.
        var listsWithoutTypes = false
        /// Every other request leaves them out too for these paths.
        var typelessPaths: Set<String> = []
        /// Names READDIR sends on top of what is in every directory.
        var extraNames: [String] = []
        /// SETSTAT refuses to change times.
        var refusesTimes = false
        /// RMDIR fails with this status for a path.
        var failRmdir: [String: UInt32] = [:]
        /// What READLINK says of a junction and of a folder.
        var readlinkOfJunction: UInt32 = 5
        var readlinkOfFolder: UInt32 = 4
        /// REALPATH answers with this prefix (`/C:` on Windows).
        var pathPrefix = ""
        /// Protocol version announced in VERSION.
        var version: UInt32 = 3
    }

    struct Stats: Sendable {
        var requests: [UInt8] = []
        var largestBatch = 0
        var setstats: [String] = []
        var fsyncs = 0
    }

    struct State: Sendable {
        var nodes: [String: Node] = [:]
        var handles: [String: Handle] = [:]
        var nextHandle = 1
        var stats = Stats()
        var gateOpen = false
    }

    /// The machine's state, shared by every connection to it.
    final class Storage: Sendable {
        private let state = Mutex(State())

        func withLock<Result: Sendable>(_ body: (inout State) throws -> Result) rethrows -> Result {
            try state.withLock { try body(&$0) }
        }
    }

    enum Handle: Sendable {
        case file(String)
        case directory(names: [String], cursor: Int)
    }

    let home = "/home/test"
    let config: Config
    let state: Storage
    private let inFD: Int32
    private let outFD: Int32
    /// Of this connection.
    let gatedReplies = Mutex<[[UInt8]]>([])

    /// The client's end, ready for `SFTPClient.connect(stream:)`.
    let clientStream: PipeByteStream

    /// Another connection to the same machine when `machine` is given: both see the same files.
    init(config: Config = Config(), machine: FakeSFTPServer? = nil) {
        self.config = config
        state = machine?.state ?? Storage()
        var toServer: [Int32] = [0, 0], toClient: [Int32] = [0, 0]
        precondition(pipe(&toServer) == 0 && pipe(&toClient) == 0)
        inFD = toServer[0]
        outFD = toClient[1]
        _ = fcntl(outFD, F_SETNOSIGPIPE, 1)
        clientStream = PipeByteStream(readFD: toClient[0], writeFD: toServer[1])
        if machine == nil {
            state.withLock {
                $0.nodes["/"] = Node(kind: .directory, mode: 0o040755)
                $0.nodes["/home"] = Node(kind: .directory, mode: 0o040755)
                $0.nodes[home] = Node(kind: .directory, mode: 0o040755)
            }
        }
        let thread = Thread { [self] in serve() }
        thread.name = "fake.sftp.server"
        thread.start()
    }

    // MARK: test helpers

    func addFile(_ path: String, _ data: [UInt8], mode: UInt32 = 0o644, mtime: UInt32 = 1_700_000_000, uid: UInt32 = 1000) {
        state.withLock { $0.nodes[path] = Node(kind: .file, data: data, mode: FileMode.regular | mode, mtime: mtime, uid: uid) }
    }

    func addDirectory(_ path: String, mode: UInt32 = 0o755) {
        state.withLock { $0.nodes[path] = Node(kind: .directory, mode: FileMode.directory | mode) }
    }

    func addSymlink(_ path: String, target: String) {
        state.withLock { $0.nodes[path] = Node(kind: .symlink, mode: FileMode.symlink | 0o777, target: target) }
    }

    func addJunction(_ path: String, target: String) {
        state.withLock { $0.nodes[path] = Node(kind: .symlink, mode: FileMode.directory | 0o755, target: target, isJunction: true) }
    }

    func addPipe(_ path: String) {
        state.withLock { $0.nodes[path] = Node(kind: .other, mode: 0o010644) }
    }

    /// Paths below `directory`, sorted.
    func paths(in directory: String) -> [String] {
        state.withLock { $0.nodes.keys.filter { $0.hasPrefix(directory + "/") }.sorted() }
    }

    func node(_ path: String) -> Node? { state.withLock { $0.nodes[path] } }

    /// Releases the replies held by `gateWritesFrom` (and every later one).
    func openGate() { state.withLock { $0.gateOpen = true } }
    var stats: Stats { state.withLock { $0.stats } }
    var openHandles: Int { state.withLock { $0.handles.count } }

    // MARK: loop

    private func serve() {
        var framer = PacketFramer()
        var held: [[UInt8]] = []
        var buffer = [UInt8](repeating: 0, count: 65536)
        var handled = 0
        loop: while true {
            var pfd = pollfd(fd: inFD, events: Int16(POLLIN), revents: 0)
            let gated = gatedReplies.withLock { !$0.isEmpty }
            let timeout: Int32 = gated ? 5 : (held.isEmpty ? -1 : 30)
            if poll(&pfd, 1, timeout) == 0 {
                held += releasedGatedReplies()
                flush(&held)
                continue
            }
            let count = buffer.withUnsafeMutableBytes { read(inFD, $0.baseAddress, 65536) }
            if count < 0, errno == EINTR { continue }
            if count <= 0 { break }
            guard let packets = try? framer.append(Array(buffer[0 ..< count])) else { break }
            for packet in packets {
                handled += 1
                if let drop = config.dropAfterRequests, handled > drop { break loop }
                if let reply = handle(packet) { held.append(reply) }
            }
            if let batch = config.reverseBatch {
                if held.count >= batch { flush(&held) }
            } else {
                flush(&held)
            }
        }
        held += releasedGatedReplies()
        flush(&held)
        close(outFD)
        close(inFD)
    }

    private func releasedGatedReplies() -> [[UInt8]] {
        guard state.withLock(\.gateOpen) else { return [] }
        return gatedReplies.withLock { replies in
            defer { replies.removeAll() }
            return replies
        }
    }

    private func flush(_ held: inout [[UInt8]]) {
        guard !held.isEmpty else { return }
        state.withLock { $0.stats.largestBatch = max($0.stats.largestBatch, held.count) }
        let ordered = config.reverseBatch == nil ? held : held.reversed()
        for reply in ordered {
            reply.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count, let base = raw.baseAddress {
                    let written = write(outFD, base + offset, raw.count - offset)
                    if written <= 0 { return }
                    offset += written
                }
            }
        }
        held.removeAll()
    }

    // MARK: replies

    func status(_ id: UInt32, _ code: UInt32, _ message: String = "") -> [UInt8] {
        var writer = PacketWriter(rawType: FXP.status)
        writer.u32(id)
        writer.u32(code)
        writer.string(message)
        writer.string("en")
        return writer.finish()
    }

    func reply(_ type: UInt8, _ id: UInt32, _ body: (inout PacketWriter) -> Void) -> [UInt8] {
        var writer = PacketWriter(rawType: type)
        writer.u32(id)
        body(&writer)
        return writer.finish()
    }

    func attrs(of node: Node, at path: String = "", listed: Bool = false) -> SFTPAttributes {
        let isTypeless = config.typelessPaths.contains(path) || (listed && config.listsWithoutTypes)
        return SFTPAttributes(
            size: config.claimedSizes[path] ?? UInt64(node.kind == .symlink ? (node.target?.utf8.count ?? 0) : node.data.count),
            uid: node.uid, gid: node.gid, permissions: isTypeless ? nil : node.mode, atime: node.mtime, mtime: node.mtime
        )
    }

    func resolve(_ path: String) -> String {
        RemotePath.normalize(path.hasPrefix("/") ? path : RemotePath.join(home, path))
    }

    /// `path` with the symlinks of its directories followed, but not a final one.
    func locate(_ path: String) -> String {
        let nodes = state.withLock { $0.nodes }
        var current = "/"
        for part in resolve(path).split(separator: "/") {
            current = RemotePath.join(followed(current, in: nodes), String(part))
        }
        return current
    }

    /// Follows symlinks (up to 8 hops).
    func followed(_ path: String, in nodes: [String: Node]) -> String {
        var current = path
        for _ in 0 ..< 8 {
            guard let node = nodes[current], node.kind == .symlink, let target = node.target else { return current }
            current = resolve(target.hasPrefix("/") ? target : RemotePath.join(RemotePath.parent(current), target))
        }
        return current
    }

    private func handle(_ packet: RawPacket) -> [UInt8]? {
        if packet.type == FXP.initialize {
            var writer = PacketWriter(rawType: FXP.version)
            writer.u32(config.version)
            for (name, data) in config.extensions {
                writer.string(name)
                writer.string(data)
            }
            return writer.finish()
        }
        var reader = ByteReader(packet.payload)
        guard let id = try? reader.u32() else { return nil }
        state.withLock { $0.stats.requests.append(packet.type) }
        do {
            return try dispatch(packet.type, id: id, reader: &reader)
        } catch FakeError.stall {
            return nil
        } catch let FakeError.status(code, message) {
            return status(id, code, message)
        } catch {
            return status(id, 5, "bad message")
        }
    }

    enum FakeError: Error {
        case status(UInt32, String)
        case stall
    }

    func check(_ path: String) throws {
        if let code = config.failPaths[path] { throw FakeError.status(code, "injected") }
    }
}
