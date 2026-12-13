import Darwin
import Foundation

/// Errors from the small POSIX layer (sockets, pipes, spawning) under the transport.
public enum SystemError: Error, Sendable, Equatable, CustomStringConvertible {
    case pathTooLong(String)
    case call(String, errno: Int32)
    case closed
    case timedOut
    case protocolViolation(String)

    public var description: String {
        switch self {
        case let .pathTooLong(path): "socket path too long: \(path)"
        case let .call(name, code): "\(name) failed: \(String(cString: strerror(code)))"
        case .closed: "connection closed"
        case .timedOut: "timed out"
        case let .protocolViolation(what): "protocol violation: \(what)"
        }
    }

    static func last(_ name: String) -> SystemError { .call(name, errno: errno) }
}

/// Blocking `AF_UNIX`/`SOCK_STREAM` helpers. Every descriptor is close-on-exec, so spawned children
/// never inherit one.
enum UnixSocket {
    /// `sun_path` holds 104 bytes including the terminating NUL.
    static let maxPathLength = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1

    static func address(_ path: String) throws(SystemError) -> sockaddr_un {
        var addr = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count <= maxPathLength else { throw .pathTooLong(path) }
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return addr
    }

    static func connect(_ path: String, timeout: TimeInterval = 5) throws(SystemError) -> Int32 {
        var addr = try address(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw .last("socket") }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let error = SystemError.last("connect")
            close(fd)
            throw error
        }
        setTimeout(fd, timeout)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    /// Binds and listens on `path` (any stale file there is removed first). Non-blocking.
    static func listen(_ path: String, backlog: Int32 = 16) throws(SystemError) -> Int32 {
        var addr = try address(path)
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw .last("socket") }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, backlog) == 0 else {
            let error = SystemError.last("bind")
            close(fd)
            throw error
        }
        chmod(path, 0o600)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        return fd
    }

    static func setTimeout(_ fd: Int32, _ seconds: TimeInterval) {
        var tv = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - floor(seconds)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Reads up to `\n` (not included). Returns nil on EOF before any byte, timeout or overflow.
    static func readLine(_ fd: Int32, limit: Int = 64 * 1024) -> Data? {
        var data = Data()
        var byte: UInt8 = 0
        while data.count < limit {
            let count = read(fd, &byte, 1)
            if count < 0, errno == EINTR { continue }
            if count <= 0 { return nil }
            if byte == UInt8(ascii: "\n") { return data }
            data.append(byte)
        }
        return nil
    }

    static func writeAll(_ fd: Int32, _ bytes: some Collection<UInt8>) throws(SystemError) {
        let buffer = Array(bytes)
        var offset = 0
        while offset < buffer.count {
            let count = buffer.withUnsafeBytes { write(fd, $0.baseAddress! + offset, buffer.count - offset) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw errno == EAGAIN ? .timedOut : .last("write") }
            offset += count
        }
    }

    static func readExactly(_ fd: Int32, _ count: Int) throws(SystemError) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let n = buffer[got...].withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0, errno == EINTR { continue }
            if n == 0 { throw .closed }
            guard n > 0 else { throw errno == EAGAIN ? .timedOut : .last("read") }
            got += n
        }
        return buffer
    }

    /// uid of the peer process, via `getpeereid`.
    static func peerUID(_ fd: Int32) -> uid_t? {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
    }
}
