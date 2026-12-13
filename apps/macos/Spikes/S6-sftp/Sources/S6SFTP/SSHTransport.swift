import Darwin
import Foundation
import Synchronization

struct RawPacket: Sendable {
    let type: UInt8
    /// Everything after the type byte (starts with the request id for every reply except VERSION).
    let payload: [UInt8]
}

/// `/usr/bin/ssh ... -s <host> sftp` spawned with posix_spawn over three pipes.
/// Reads happen on a dedicated thread (blocking read(2), never on the cooperative pool);
/// writes go through a serial DispatchQueue so a full pipe never blocks an actor.
final class SSHTransport: Sendable {
    let pid: pid_t
    let packets: AsyncThrowingStream<RawPacket, any Error>
    private let continuation: AsyncThrowingStream<RawPacket, any Error>.Continuation
    private let stdinFD: Int32
    private let stdoutFD: Int32
    private let stderrFD: Int32
    private let writeQueue = DispatchQueue(label: "s6.sftp.write", qos: .userInitiated)
    private let inputClosed = Mutex(false)
    private let stderrTail = Mutex("")
    private let stderrDone = DispatchSemaphore(value: 0)

    init(executable: String, arguments: [String]) throws {
        var inP: [Int32] = [0, 0], outP: [Int32] = [0, 0], errP: [Int32] = [0, 0]
        guard pipe(&inP) == 0, pipe(&outP) == 0, pipe(&errP) == 0 else { throw SFTPError.spawnFailed(errno) }

        var fa: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fa)
        defer { posix_spawn_file_actions_destroy(&fa) }
        posix_spawn_file_actions_adddup2(&fa, inP[0], 0)
        posix_spawn_file_actions_adddup2(&fa, outP[1], 1)
        posix_spawn_file_actions_adddup2(&fa, errP[1], 2)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // CLOEXEC_DEFAULT: the child gets only fds 0/1/2 (no leaked pipes from other sessions).
        // SETSIGDEF: SIGPIPE is ignored in this process; give ssh the default disposition back.
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGPIPE)
        posix_spawnattr_setsigdefault(&attr, &defaults)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF))

        var env = ProcessInfo.processInfo.environment
        env["SSH_AUTH_SOCK"] = nil
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin" // GUI apps do not inherit a login PATH
        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable, &fa, &attr, argv, envp)
        close(inP[0]); close(outP[1]); close(errP[1])
        guard rc == 0 else {
            close(inP[1]); close(outP[0]); close(errP[0])
            throw SFTPError.spawnFailed(rc)
        }
        self.pid = pid
        stdinFD = inP[1]
        stdoutFD = outP[0]
        stderrFD = errP[0]
        (packets, continuation) = AsyncThrowingStream<RawPacket, any Error>.makeStream()
    }

    func start() {
        let reader = Thread { [self] in readLoop() }
        reader.name = "s6.sftp.read"
        reader.qualityOfService = .userInitiated
        reader.start()
        let errReader = Thread { [self] in stderrLoop() }
        errReader.name = "s6.sftp.stderr"
        errReader.start()
    }

    /// Enqueue raw bytes; ordering is preserved by the serial queue.
    func write(_ bytes: [UInt8]) {
        writeQueue.async { [self] in
            if inputClosed.withLock({ $0 }) { return }
            bytes.withUnsafeBytes { raw in
                var off = 0
                while off < raw.count {
                    let n = Darwin.write(stdinFD, raw.baseAddress! + off, raw.count - off)
                    if n < 0 {
                        if errno == EINTR { continue }
                        return // EPIPE: the reader sees EOF and fails every pending request.
                    }
                    off += n
                }
            }
        }
    }

    /// Graceful close: EOF on ssh's stdin -> channel EOF -> sftp-server exits -> ssh exits.
    func closeInput() {
        writeQueue.async { [self] in
            let already = inputClosed.withLock { v in defer { v = true }; return v }
            if !already { close(stdinFD) }
        }
    }

    func terminate() { kill(pid, SIGTERM) }

    private func readLoop() {
        let cap = 256 * 1024
        var tmp = [UInt8](repeating: 0, count: cap)
        var buf = [UInt8]()
        buf.reserveCapacity(4 * cap)
        var start = 0
        var protocolError: SFTPError?
        outer: while true {
            let n = tmp.withUnsafeMutableBytes { Darwin.read(stdoutFD, $0.baseAddress, cap) }
            if n < 0, errno == EINTR { continue }
            if n <= 0 { break }
            buf.append(contentsOf: tmp[0 ..< n])
            while buf.count - start >= 4 {
                let len = Int(UInt32(buf[start]) << 24 | UInt32(buf[start + 1]) << 16 | UInt32(buf[start + 2]) << 8 | UInt32(buf[start + 3]))
                guard len >= 1, len <= 1 << 20 else { protocolError = .badMessage("packet length \(len)"); break outer }
                guard buf.count - start - 4 >= len else { break }
                continuation.yield(RawPacket(type: buf[start + 4], payload: Array(buf[start + 5 ..< start + 4 + len])))
                start += 4 + len
            }
            if start == buf.count { buf.removeAll(keepingCapacity: true); start = 0 }
            else if start > cap { buf.removeFirst(start); start = 0 }
        }
        close(stdoutFD)
        if let protocolError { terminate(); continuation.finish(throwing: protocolError); return }
        var status: Int32 = 0
        var exitCode: Int32?
        if waitpid(pid, &status, 0) == pid {
            exitCode = status & 0x7F == 0 ? (status >> 8) & 0xFF : -(status & 0x7F) // negative = signal
        }
        _ = stderrDone.wait(timeout: .now() + 2)
        continuation.finish(throwing: SFTPError.connectionClosed(exitStatus: exitCode, stderr: stderrTail.withLock { $0 }))
    }

    private func stderrLoop() {
        var tmp = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = tmp.withUnsafeMutableBytes { Darwin.read(stderrFD, $0.baseAddress, 4096) }
            if n < 0, errno == EINTR { continue }
            if n <= 0 { break }
            let s = String(decoding: tmp[0 ..< n], as: UTF8.self)
            stderrTail.withLock { $0 = String(($0 + s).suffix(4096)) }
        }
        close(stderrFD)
        stderrDone.signal()
    }
}
