import Darwin
import Foundation
import Synchronization

/// `SFTPByteStream` over file descriptors: a child process's pipes, or a pipe pair in tests.
///
/// Reads run on a dedicated thread (blocking read(2), never on the cooperative pool). Writes go
/// through a serial queue, so a full pipe never blocks an actor and ordering is preserved.
public final class PipeByteStream: SFTPByteStream {
    public let incoming: AsyncThrowingStream<[UInt8], any Error>
    /// The child process, or nil for plain pipes.
    public let pid: pid_t?
    private let continuation: AsyncThrowingStream<[UInt8], any Error>.Continuation
    private let readFD: Int32
    private let writeFD: Int32
    private let stderrFD: Int32?
    private let writeQueue = DispatchQueue(label: "termio.sftp.write", qos: .userInitiated)
    private let inputClosed = Mutex(false)
    private let terminated = Mutex(false)
    private let stderrTail = Mutex("")
    private let exit = Mutex<SFTPExitInfo?>(nil)
    private let stderrDone = DispatchSemaphore(value: 0)

    /// Takes ownership of the descriptors and starts reading immediately.
    public init(readFD: Int32, writeFD: Int32, stderrFD: Int32? = nil, pid: pid_t? = nil) {
        self.readFD = readFD
        self.writeFD = writeFD
        self.stderrFD = stderrFD
        self.pid = pid
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
        (incoming, continuation) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
        start()
    }

    deinit {
        // Runs only after both reader threads ended (they retain self); no queued writes remain
        // either (each one retains self), so the descriptors can be closed directly.
        if let pid, exit.withLock({ $0 }) == nil { kill(pid, SIGTERM) }
        if !inputClosed.withLock({ $0 }) { close(writeFD) }
    }

    public var exitInfo: SFTPExitInfo? { exit.withLock { $0 } }

    public func send(_ bytes: [UInt8]) {
        writeQueue.async { [self] in
            if inputClosed.withLock({ $0 }) { return }
            bytes.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < raw.count {
                    let written = Darwin.write(writeFD, base + offset, raw.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        return // EPIPE: the reader sees EOF and fails every pending request.
                    }
                    offset += written
                }
            }
        }
    }

    public func closeInput() {
        writeQueue.async { [self] in closeWriteSide() }
    }

    public func terminate() {
        let already = terminated.withLock { value in
            defer { value = true }
            return value
        }
        if already { return }
        if let pid, exit.withLock({ $0 }) == nil {
            kill(pid, SIGTERM)
        } else if pid == nil {
            writeQueue.async { [self] in closeWriteSide() }
        }
    }

    private func closeWriteSide() {
        let already = inputClosed.withLock { value in
            defer { value = true }
            return value
        }
        if !already { close(writeFD) }
    }

    private func start() {
        let reader = Thread { [self] in readLoop() }
        reader.name = "termio.sftp.read"
        reader.qualityOfService = .userInitiated
        reader.start()
        if stderrFD != nil {
            let errReader = Thread { [self] in stderrLoop() }
            errReader.name = "termio.sftp.stderr"
            errReader.start()
        } else {
            stderrDone.signal()
        }
    }

    private func readLoop() {
        let capacity = 256 * 1024
        var chunk = [UInt8](repeating: 0, count: capacity)
        while true {
            let count = chunk.withUnsafeMutableBytes { Darwin.read(readFD, $0.baseAddress, capacity) }
            if count < 0, errno == EINTR { continue }
            if count <= 0 { break }
            continuation.yield(Array(chunk[0 ..< count]))
        }
        close(readFD)
        var exitCode: Int32?
        if let pid {
            var status: Int32 = 0
            if waitpid(pid, &status, 0) == pid {
                exitCode = status & 0x7F == 0 ? (status >> 8) & 0xFF : -(status & 0x7F)
            }
        }
        _ = stderrDone.wait(timeout: .now() + 2)
        let info = SFTPExitInfo(status: exitCode, stderrTail: stderrTail.withLock { $0 })
        exit.withLock { $0 = info }
        writeQueue.async { [self] in closeWriteSide() }
        continuation.finish(throwing: SFTPError.connectionLost(exitStatus: info.status, stderr: info.stderrTail))
    }

    private func stderrLoop() {
        guard let stderrFD else { return }
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = chunk.withUnsafeMutableBytes { Darwin.read(stderrFD, $0.baseAddress, 4096) }
            if count < 0, errno == EINTR { continue }
            if count <= 0 { break }
            let text = String(decoding: chunk[0 ..< count], as: UTF8.self) // swiftlint:disable:this optional_data_string_conversion
            stderrTail.withLock { $0 = String(($0 + text).suffix(4096)) }
        }
        close(stderrFD)
        stderrDone.signal()
    }
}

extension PipeByteStream {
    /// Spawns `executable` with only fds 0/1/2 inherited, SIGPIPE at its default, an explicit
    /// environment, and returns a stream over its stdin/stdout (stderr is captured as a tail).
    public static func spawn(executable: String, arguments: [String], environment: [String: String]) throws -> PipeByteStream {
        var inPipe: [Int32] = [0, 0], outPipe: [Int32] = [0, 0], errPipe: [Int32] = [0, 0]
        guard pipe(&inPipe) == 0 else { throw SFTPError.spawnFailed(errno) }
        guard pipe(&outPipe) == 0 else { closeAll(inPipe); throw SFTPError.spawnFailed(errno) }
        guard pipe(&errPipe) == 0 else { closeAll(inPipe + outPipe); throw SFTPError.spawnFailed(errno) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, inPipe[0], 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGPIPE)
        posix_spawnattr_setsigdefault(&attr, &defaults)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF))

        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable, &actions, &attr, argv, envp)
        closeAll([inPipe[0], outPipe[1], errPipe[1]])
        guard rc == 0 else {
            closeAll([inPipe[1], outPipe[0], errPipe[0]])
            throw SFTPError.spawnFailed(rc)
        }
        return PipeByteStream(readFD: outPipe[0], writeFD: inPipe[1], stderrFD: errPipe[0], pid: pid)
    }

    private static func closeAll(_ fds: [Int32]) {
        fds.forEach { close($0) }
    }
}
