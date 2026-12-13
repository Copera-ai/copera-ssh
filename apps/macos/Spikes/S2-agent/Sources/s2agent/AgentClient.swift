import Darwin

/// Minimal ssh-agent protocol client (draft-miller-ssh-agent).
/// Frame: uint32 length | byte type | payload.
enum AgentMessage {
    static let failure: UInt8 = 5
    static let success: UInt8 = 6
    static let requestIdentities: UInt8 = 11
    static let identitiesAnswer: UInt8 = 12
    static let addIdentity: UInt8 = 17
    static let removeIdentity: UInt8 = 18
    static let removeAllIdentities: UInt8 = 19
    static let addIdConstrained: UInt8 = 25
    static let constrainLifetime: UInt8 = 1
    static let constrainConfirm: UInt8 = 2
}

struct AgentError: Error, CustomStringConvertible {
    let description: String
}

final class AgentClient {
    private let fd: Int32

    init(socketPath: String) throws {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw AgentError(description: "socket: errno \(errno)") }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = Array(socketPath.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard path.count < capacity else {
            close(fd)
            throw AgentError(description: "socket path too long (\(path.count) >= \(capacity))")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: path)
            raw[path.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            close(fd)
            throw AgentError(description: "connect \(socketPath): errno \(code)")
        }
    }

    deinit { close(fd) }

    /// Sends one request and returns (type, payload) of the reply.
    func request(_ body: inout SSHWriter) throws -> (UInt8, [UInt8]) {
        var frame = SSHWriter()
        frame.string(body.bytes)
        body.wipe()
        defer { frame.wipe() }
        try writeAll(frame.bytes)
        var header = SSHReader(try readExactly(4))
        let length = try header.u32()
        guard length >= 1, length <= 256 * 1024 else { throw AgentError(description: "bad reply length \(length)") }
        let reply = try readExactly(Int(length))
        return (reply[0], Array(reply.dropFirst()))
    }

    func add(_ key: OpenSSHPrivateKey, lifetime: UInt32?) throws {
        var body = SSHWriter()
        body.u8(lifetime == nil ? AgentMessage.addIdentity : AgentMessage.addIdConstrained)
        key.writeAgentIdentity(into: &body)
        if let lifetime {
            body.u8(AgentMessage.constrainLifetime)
            body.u32(lifetime)
        }
        try expectSuccess(request(&body), "add")
    }

    func remove(publicBlob: [UInt8]) throws {
        var body = SSHWriter()
        body.u8(AgentMessage.removeIdentity)
        body.string(publicBlob)
        try expectSuccess(request(&body), "remove")
    }

    func removeAll() throws {
        var body = SSHWriter()
        body.u8(AgentMessage.removeAllIdentities)
        try expectSuccess(request(&body), "removeAll")
    }

    /// Returns (publicBlob, comment) for every identity the agent holds.
    func identities() throws -> [(blob: [UInt8], comment: String)] {
        var body = SSHWriter()
        body.u8(AgentMessage.requestIdentities)
        let (type, payload) = try request(&body)
        guard type == AgentMessage.identitiesAnswer else { throw AgentError(description: "list: reply \(type)") }
        var reader = SSHReader(payload)
        let count = try reader.u32()
        return try (0 ..< count).map { _ in (try reader.string(), try reader.text()) }
    }

    private func expectSuccess(_ reply: (UInt8, [UInt8]), _ what: String) throws {
        guard reply.0 == AgentMessage.success else { throw AgentError(description: "\(what): agent replied \(reply.0)") }
    }

    private func writeAll(_ bytes: [UInt8]) throws {
        var sent = 0
        while sent < bytes.count {
            let count = bytes[sent...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            guard count > 0 else { throw AgentError(description: "write: errno \(errno)") }
            sent += count
        }
    }

    private func readExactly(_ count: Int) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let n = buffer[got...].withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            guard n > 0 else { throw AgentError(description: "read: eof/errno \(errno)") }
            got += n
        }
        return buffer
    }
}
