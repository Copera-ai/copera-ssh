import Darwin
import Foundation
@testable import SSHTransport

/// A private `ssh-agent -D` on a socket inside the test's temp dir, plus a blocking one-shot client.
/// Test-only; the production agent lifecycle belongs to `SSHTransport`'s agent manager.
final class TestAgent {
    let socket: String
    private let process = Process()

    init(directory: URL) throws {
        socket = directory.appendingPathComponent("agent.sock").path
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-agent")
        process.arguments = ["-D", "-a", socket]
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": directory.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        for _ in 0 ..< 100 where !FileManager.default.fileExists(atPath: socket) {
            usleep(20000)
        }
        guard FileManager.default.fileExists(atPath: socket) else { throw TestFailure("ssh-agent did not start") }
    }

    func stop() {
        process.terminate()
        process.waitUntilExit()
    }

    func send(_ frame: Data) throws -> [UInt8] {
        try exchange([UInt8](frame))
    }

    func send(_ frame: SecretBytes) throws -> [UInt8] {
        try exchange(frame.bytes)
    }

    /// Writes one framed request and returns the reply body (type byte first).
    private func exchange(_ frame: [UInt8]) throws -> [UInt8] {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw TestFailure("socket() failed") }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in socket.utf8.enumerated() where index < raw.count - 1 { raw[index] = byte }
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { throw TestFailure("connect() failed") }
        guard frame.withUnsafeBytes({ write(fd, $0.baseAddress, $0.count) }) == frame.count else { throw TestFailure("short write") }
        let header = try readExactly(fd, 4)
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        return try readExactly(fd, length)
    }

    private func readExactly(_ fd: Int32, _ count: Int) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let got = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress! + offset, count - offset) }
            guard got > 0 else { throw TestFailure("agent closed the connection") }
            offset += got
        }
        return buffer
    }
}
