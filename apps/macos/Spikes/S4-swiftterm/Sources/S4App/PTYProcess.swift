// Own PTY wrapper: openpty + posix_spawn (no fork in a multithreaded process).
//
// - POSIX_SPAWN_SETSID + opening the replica in a file action gives a new session but, on
//   Darwin, NOT a controlling tty (verified: tcgetpgrp == 0, ssh never sees SIGWINCH). A
//   tiny trampoline (S4PtyExec) does TIOCSCTTY and execs the real program.
// - POSIX_SPAWN_CLOEXEC_DEFAULT: the child inherits only fds 0/1/2 (no leaked
//   sockets, keychain or GRDB descriptors), closing forkpty's CLOEXEC race.
// - SETSIGDEF/SETSIGMASK: default dispositions and an empty mask in the child.
// - The environment is exactly what the caller passes (no inheritance).
// - Output is read on a private serial queue and handed to a @Sendable sink
//   (TerminalView.feedSender is thread-safe), so the main actor never sees bytes.
import Darwin
import Dispatch
import Foundation
import Synchronization

enum PTYError: Error, CustomStringConvertible {
    case openpty(Int32), spawn(Int32)
    var description: String {
        switch self {
        case .openpty(let e): "openpty failed: \(String(cString: strerror(e)))"
        case .spawn(let e): "posix_spawn failed: \(String(cString: strerror(e)))"
        }
    }
}

final class PTYProcess: Sendable {
    struct Configuration: Sendable {
        var executable: String
        var arguments: [String]          // argv[1...]
        var environment: [String: String]
        var size: winsize
        /// Helper that does ioctl(0, TIOCSCTTY) then execv(argv[1]). nil = spawn directly
        /// (no controlling tty: no SIGWINCH, no /dev/tty).
        var cttyTrampoline: String?
    }

    let pid: pid_t
    private let primary: Int32
    private let queue = DispatchQueue(label: "s4.pty.read", qos: .userInteractive)
    private let writeQueue = DispatchQueue(label: "s4.pty.write")
    private let shared = Shared()
    nonisolated(unsafe) private var readSource: (any DispatchSourceRead)?
    nonisolated(unsafe) private var exitSource: (any DispatchSourceProcess)?
    var bytesRead: Int { shared.bytesRead.load(ordering: .relaxed) }

    fileprivate struct State { var exited = false; var closed = false }
    /// Mutex/Atomic are ~Copyable, so closures capture this class instead.
    private final class Shared: Sendable {
        let state = Mutex(State())
        let bytesRead = Atomic<Int>(0)
    }

    /// - Parameters:
    ///   - onOutput: called on the PTY queue with each chunk (borrowed buffer, copy if kept).
    ///   - onExit: called once, on the PTY queue, after output is drained. nil = signal.
    init(_ config: Configuration,
         onOutput: @escaping @Sendable (UnsafeRawBufferPointer) -> Void,
         onExit: @escaping @Sendable (_ exitCode: Int32?, _ signal: Int32?) -> Void) throws {
        var primaryFD: Int32 = -1, replicaFD: Int32 = -1
        var size = config.size
        guard openpty(&primaryFD, &replicaFD, nil, nil, &size) == 0 else { throw PTYError.openpty(errno) }
        // Keep the replica open in the parent until the child has opened it: on Darwin the
        // last close of the replica resets the window size to 0x0.
        defer { close(replicaFD) }
        _ = fcntl(primaryFD, F_SETFD, FD_CLOEXEC)
        _ = fcntl(primaryFD, F_SETFL, fcntl(primaryFD, F_GETFL) | O_NONBLOCK)
        let replicaPath = String(cString: ptsname(primaryFD))

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT
                                              | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all); sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attr, &all)
        posix_spawnattr_setsigmask(&attr, &none)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        // NB: opened after setsid but still NOT the controlling tty on Darwin (see S4PtyExec).
        posix_spawn_file_actions_addopen(&actions, 0, replicaPath, O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&actions, 0, 1)
        posix_spawn_file_actions_adddup2(&actions, 0, 2)

        let path = config.cttyTrampoline ?? config.executable
        let argv = ((config.cttyTrampoline.map { [$0] } ?? []) + [config.executable] + config.arguments)
            .map { strdup($0) } + [nil]
        let envp = config.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var child: pid_t = 0
        let rc = posix_spawn(&child, path, &actions, &attr, argv, envp)
        guard rc == 0 else { close(primaryFD); throw PTYError.spawn(rc) }
        pid = child
        primary = primaryFD

        let fd = primaryFD, queue = queue, shared = shared
        let buffer = ReadBuffer()   // touched only on `queue`
        // Returns false on EOF/EIO (replica closed).
        @Sendable func drain() -> Bool {
            while true {
                let n = read(fd, buffer.bytes.baseAddress, buffer.bytes.count)
                if n > 0 {
                    shared.bytesRead.add(n, ordering: .relaxed)
                    onOutput(UnsafeRawBufferPointer(rebasing: buffer.bytes[0..<n]))
                    continue
                }
                if n < 0 && (errno == EAGAIN || errno == EINTR) { return true }
                return false
            }
        }
        let rs = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        let ps = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: queue)
        rs.setEventHandler { if !drain() { rs.cancel() } }
        rs.setCancelHandler {
            // The fd is closed only here (after the source stops watching it), under the
            // lock that write()/resize() use, so they never touch a reused descriptor.
            shared.state.withLock { $0.closed = true; close(fd) }
        }
        ps.setEventHandler {
            ps.cancel()
            var status: Int32 = 0
            while waitpid(child, &status, 0) == -1 && errno == EINTR {}
            // Same queue as the reader: everything already readable is delivered first.
            if !rs.isCancelled { _ = drain(); rs.cancel() }
            shared.state.withLock { $0.exited = true }
            let sig = status & 0x7f
            onExit(sig == 0 ? (status >> 8) & 0xff : nil, sig == 0 ? nil : sig)
        }
        readSource = rs
        exitSource = ps
        rs.activate()
        ps.activate()
    }

    /// Thread-safe; writes are ordered on a private queue.
    func write(_ bytes: [UInt8]) {
        let fd = primary, shared = shared
        writeQueue.async {
            var offset = 0
            while offset < bytes.count {
                let n: Int? = shared.state.withLock { st in
                    guard !st.closed else { return nil }
                    return bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + offset, bytes.count - offset) }
                }
                guard let n else { return }
                if n > 0 { offset += n; continue }
                if n < 0 && (errno == EAGAIN || errno == EINTR) {
                    var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&p, 1, 100)
                    continue
                }
                return
            }
        }
    }

    /// TIOCSWINSZ on the primary: the kernel sends SIGWINCH to the foreground group (ssh),
    /// which forwards a window-change request to the server.
    func resize(cols: Int, rows: Int, pixelWidth: Int = 0, pixelHeight: Int = 0) {
        let fd = primary
        var ws = winsize(ws_row: UInt16(rows), ws_col: UInt16(cols),
                         ws_xpixel: UInt16(clamping: pixelWidth), ws_ypixel: UInt16(clamping: pixelHeight))
        shared.state.withLock { st in
            guard !st.closed else { return }
            let rc = ioctl(fd, TIOCSWINSZ, &ws)
            if ProcessInfo.processInfo.environment["S4_DEBUG"] != nil {
                var cur = winsize(); _ = ioctl(fd, TIOCGWINSZ, &cur)
                print("S4 debug TIOCSWINSZ rc=\(rc) errno=\(errno) now=\(cur.ws_row)x\(cur.ws_col) pgrp=\(tcgetpgrp(fd)) pid=\(pid)")
            }
        }
    }

    func terminate(_ signal: Int32 = SIGHUP) {
        if !shared.state.withLock({ $0.exited }) { kill(pid, signal) }
    }
}

/// Scratch read buffer confined to the PTY's serial queue (hence @unchecked).
private final class ReadBuffer: @unchecked Sendable {
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 128 * 1024, alignment: 16)
    deinit { bytes.deallocate() }
}
