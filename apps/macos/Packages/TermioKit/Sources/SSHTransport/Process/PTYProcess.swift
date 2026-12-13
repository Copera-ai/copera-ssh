import Darwin
import Dispatch
import Foundation
import Synchronization

/// How a child process ended.
public enum ProcessExit: Sendable, Equatable {
    case exited(Int32)
    case signaled(Int32)

    init(waitStatus status: Int32) {
        let signal = status & 0x7F
        self = signal == 0 ? .exited((status >> 8) & 0xFF) : .signaled(signal)
    }

    public var exitCode: Int32? {
        if case let .exited(code) = self { return code }
        return nil
    }
}

/// A program running on a fresh PTY: `openpty` + `posix_spawn` (no `fork` in a threaded process).
///
/// - `POSIX_SPAWN_SETSID` + the replica opened as fd 0/1/2, then the `termio-pty` trampoline makes
///   it the controlling terminal (Darwin's posix_spawn can't), so ssh receives SIGWINCH.
/// - `POSIX_SPAWN_CLOEXEC_DEFAULT`: the child inherits only fds 0–2.
/// - Default signal dispositions and an empty mask; the environment is exactly the one given.
/// - Output is read on a private serial queue and handed to a `@Sendable` sink; the exit is
///   reported once, after the last output was delivered, and the child is always reaped.
final class PTYProcess: Sendable {
    struct Configuration: Sendable {
        var executable: String
        var arguments: [String]
        var environment: [String: String]
        var cols: Int
        var rows: Int
        /// `termio-pty`; nil spawns directly (no controlling tty).
        var trampoline: String?
    }

    let pid: pid_t
    private let primary: Int32
    private let writeQueue = DispatchQueue(label: "termio.pty.write")
    private let shared: Shared

    private struct State {
        var exited = false
        var closed = false
    }

    /// `Mutex` is ~Copyable, so closures capture this class.
    private final class Shared: Sendable {
        let state = Mutex(State())
        let sources = Mutex<[any DispatchSourceProtocol]>([])
    }

    init(
        _ config: Configuration,
        onOutput: @escaping @Sendable (UnsafeRawBufferPointer) -> Void,
        onExit: @escaping @Sendable (ProcessExit) -> Void
    ) throws(SystemError) {
        var primaryFD: Int32 = -1
        var replicaFD: Int32 = -1
        var size = winsize(ws_row: UInt16(clamping: config.rows), ws_col: UInt16(clamping: config.cols), ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&primaryFD, &replicaFD, nil, nil, &size) == 0 else { throw .last("openpty") }
        // Keep the replica open until the child has opened it: the last close resets the size.
        defer { close(replicaFD) }
        _ = fcntl(primaryFD, F_SETFD, FD_CLOEXEC)
        _ = fcntl(replicaFD, F_SETFD, FD_CLOEXEC)
        _ = fcntl(primaryFD, F_SETFL, fcntl(primaryFD, F_GETFL) | O_NONBLOCK)
        let replicaPath = String(cString: ptsname(primaryFD))

        let argv = (config.trampoline.map { [$0] } ?? []) + [config.executable] + config.arguments
        let child: pid_t
        do {
            child = try Spawner.spawn(
                path: config.trampoline ?? config.executable, argv: argv, environment: config.environment,
                newSession: true, fileActions: { actions in
                    posix_spawn_file_actions_addopen(&actions, 0, replicaPath, O_RDWR, 0)
                    posix_spawn_file_actions_adddup2(&actions, 0, 1)
                    posix_spawn_file_actions_adddup2(&actions, 0, 2)
                }
            )
        } catch {
            close(primaryFD)
            throw error
        }
        pid = child
        primary = primaryFD
        shared = Shared()
        start(fd: primaryFD, child: child, onOutput: onOutput, onExit: onExit)
    }

    private func start(
        fd: Int32, child: pid_t,
        onOutput: @escaping @Sendable (UnsafeRawBufferPointer) -> Void,
        onExit: @escaping @Sendable (ProcessExit) -> Void
    ) {
        let queue = DispatchQueue(label: "termio.pty.read", qos: .userInteractive)
        let shared = shared
        let buffer = ReadBuffer()
        // Returns false on EOF/EIO (every replica descriptor closed).
        @Sendable func drain() -> Bool {
            while true {
                let count = read(fd, buffer.bytes.baseAddress, buffer.bytes.count)
                if count > 0 {
                    onOutput(UnsafeRawBufferPointer(rebasing: buffer.bytes[0 ..< count]))
                    continue
                }
                return count < 0 && (errno == EAGAIN || errno == EINTR)
            }
        }
        let reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        let exitWatch = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: queue)
        reader.setEventHandler { if !drain() { reader.cancel() } }
        reader.setCancelHandler {
            // Closed only here, under the lock write()/resize() take, so they never hit a reused fd.
            shared.state.withLock {
                $0.closed = true
                close(fd)
            }
        }
        exitWatch.setEventHandler {
            exitWatch.cancel()
            let status = Spawner.reap(child)
            // Same queue as the reader: everything already readable is delivered first.
            if !reader.isCancelled {
                _ = drain()
                reader.cancel()
            }
            shared.state.withLock { $0.exited = true }
            onExit(ProcessExit(waitStatus: status))
        }
        shared.sources.withLock { $0 = [reader, exitWatch] }
        reader.activate()
        exitWatch.activate()
    }

    /// Thread-safe; writes keep their order.
    func write(_ bytes: [UInt8]) {
        let fd = primary
        let shared = shared
        writeQueue.async {
            var offset = 0
            while offset < bytes.count {
                let count: Int? = shared.state.withLock { state in
                    guard !state.closed else { return nil }
                    return bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + offset, bytes.count - offset) }
                }
                guard let count else { return }
                if count > 0 {
                    offset += count
                } else if count < 0, errno == EAGAIN || errno == EINTR {
                    var poller = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&poller, 1, 100)
                } else {
                    return
                }
            }
        }
    }

    /// `TIOCSWINSZ` on the primary: the kernel sends SIGWINCH to ssh, which tells the server.
    func resize(cols: Int, rows: Int) {
        let fd = primary
        var size = winsize(ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: cols), ws_xpixel: 0, ws_ypixel: 0)
        shared.state.withLock { state in
            guard !state.closed else { return }
            _ = ioctl(fd, TIOCSWINSZ, &size)
        }
    }

    var hasExited: Bool { shared.state.withLock { $0.exited } }

    func signal(_ signal: Int32) {
        if !hasExited { kill(pid, signal) }
    }
}

/// Scratch read buffer confined to the PTY's serial queue.
private final class ReadBuffer: @unchecked Sendable {
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 1024, alignment: 16)
    deinit { bytes.deallocate() }
}
