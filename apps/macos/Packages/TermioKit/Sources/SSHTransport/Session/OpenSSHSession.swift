import Darwin
import Foundation
import Synchronization

/// A connection driven by `/usr/bin/ssh` in a PTY. Created by `OpenSSHTransport`.
///
/// Inputs arrive on three paths, all funnelled into one locked state: the PTY reader (output),
/// the `-E` log FIFO (stages) and the askpass server (prompts and the LocalCommand
/// "authenticated" event). The final stage is decided once ssh has exited and its log is drained.
public final class OpenSSHSession: Session, Sendable {
    public let id = UUID()
    public let output: AsyncStream<[UInt8]>
    public let controlPath: String?
    let request: ConnectionRequest
    let directory: String
    let knownHosts: KnownHostsFile
    let store: any KnownHostsStore
    let outputSink: AsyncStream<[UInt8]>.Continuation
    let state = Mutex(State())
    private let cleanupAction = Mutex<(@Sendable () -> Void)?>(nil)
    private let process = Mutex<PTYProcess?>(nil)
    private let log = Mutex<LogPipe?>(nil)

    static let maxLogLines = 2000
    static let tailBytes = 4096

    struct State {
        var stage: SessionStage = .resolving
        var stageSubscribers: [UUID: AsyncStream<SessionStage>.Continuation] = [:]
        var logSubscribers: [UUID: AsyncStream<String>.Continuation] = [:]
        var finishWaiters: [CheckedContinuation<SessionStage, Never>] = []
        var logLines: [String] = []
        var tail: [UInt8] = []
        var exitStatusFromLog: Int32?
        var seenPrompts: Set<String> = []
        var hostKeyDecision: HostKeyDecision?
        var cancelled = false
        var disconnectRequested = false
        var startupArmed = false
        var startupSent = false
        var knownHostsSaved = false
    }

    init(
        request: ConnectionRequest, directory: String, knownHosts: KnownHostsFile, store: any KnownHostsStore,
        controlPath: String?
    ) {
        (output, outputSink) = AsyncStream<[UInt8]>.makeStream(bufferingPolicy: .unbounded)
        self.request = request
        self.directory = directory
        self.knownHosts = knownHosts
        self.store = store
        self.controlPath = controlPath
    }

    /// Runs once when the session has ended (the transport unregisters the token, deletes files).
    var onCleanup: (@Sendable () -> Void)? {
        get { cleanupAction.withLock { $0 } }
        set { cleanupAction.withLock { $0 = newValue } }
    }

    deinit {
        process.withLock { $0?.signal(SIGHUP) }
    }

    // MARK: - Start

    func start(command: SSHCommand, logPath: String, trampoline: String) throws(SystemError) {
        let pipe = try LogPipe(path: logPath) { [weak self] line in self?.handleLogLine(line) }
        log.withLock { $0 = pipe }
        let config = PTYProcess.Configuration(
            executable: command.executable, arguments: command.arguments, environment: command.environment,
            cols: request.terminal.cols, rows: request.terminal.rows, trampoline: trampoline
        )
        let pty = try PTYProcess(
            config,
            onOutput: { [weak self] chunk in self?.handleOutput(Array(chunk)) },
            onExit: { [weak self] exit in self?.processExited(exit) }
        )
        process.withLock { $0 = pty }
    }

    // MARK: - PTYChannel

    public func write(_ bytes: [UInt8]) {
        process.withLock { $0?.write(bytes) }
    }

    public func resize(cols: Int, rows: Int) {
        process.withLock { $0?.resize(cols: cols, rows: rows) }
    }

    /// The ssh process id (tests and diagnostics).
    public var processID: pid_t? { process.withLock { $0?.pid } }

    // MARK: - Session

    public var stage: SessionStage { state.withLock { $0.stage } }

    public var logLines: [String] { state.withLock { $0.logLines } }

    public func stageUpdates() -> AsyncStream<SessionStage> {
        let (stream, continuation) = AsyncStream<SessionStage>.makeStream(bufferingPolicy: .unbounded)
        let key = UUID()
        let current = state.withLock { state -> SessionStage in
            if !state.stage.isFinal { state.stageSubscribers[key] = continuation }
            return state.stage
        }
        continuation.yield(current)
        if current.isFinal { continuation.finish() }
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.stageSubscribers.removeValue(forKey: key) }
        }
        return stream
    }

    public func logUpdates() -> AsyncStream<String> {
        let (stream, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .unbounded)
        let key = UUID()
        let finished = state.withLock { state -> Bool in
            if !state.stage.isFinal { state.logSubscribers[key] = continuation }
            return state.stage.isFinal
        }
        if finished { continuation.finish() }
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.logSubscribers.removeValue(forKey: key) }
        }
        return stream
    }

    public func disconnect() async {
        let pty = state.withLock { state -> PTYProcess? in
            guard !state.stage.isFinal else { return nil }
            state.disconnectRequested = true
            return process.withLock { $0 }
        }
        guard let pty else { return }
        pty.signal(SIGHUP)
        let killer = Task.detached {
            try? await Task.sleep(for: .seconds(3))
            pty.signal(SIGKILL)
        }
        _ = await finished()
        killer.cancel()
    }

    public func waitUntilFinished() async -> SessionStage {
        await withTaskCancellationHandler {
            await finished()
        } onCancel: {
            Task.detached { [weak self] in await self?.disconnect() }
        }
    }

    private func finished() async -> SessionStage {
        await withCheckedContinuation { continuation in
            let final = state.withLock { state -> SessionStage? in
                if state.stage.isFinal { return state.stage }
                state.finishWaiters.append(continuation)
                return nil
            }
            if let final { continuation.resume(returning: final) }
        }
    }

    // MARK: - Stage machine

    /// Moves forward only (same-rank updates refine `connecting`/`authenticating`).
    func advance(to next: SessionStage) {
        let (subscribers, reachedAuthenticated) = state.withLock { state -> ([AsyncStream<SessionStage>.Continuation], Bool) in
            guard !state.stage.isFinal, next.rank >= state.stage.rank, next != state.stage else { return ([], false) }
            let wasAuthenticated = state.stage.rank >= SessionStage.authenticated.rank
            state.stage = next
            if next.rank >= SessionStage.authenticated.rank, !state.startupSent { state.startupArmed = true }
            return (Array(state.stageSubscribers.values), !wasAuthenticated && next.rank >= SessionStage.authenticated.rank)
        }
        subscribers.forEach { $0.yield(next) }
        if reachedAuthenticated { didAuthenticate() }
    }

    private func didAuthenticate() {
        persistAcceptedHostKeys()
        // Normally the first shell output types the command; this covers a silent shell.
        Task.detached { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            self?.sendStartupCommandIfArmed()
        }
    }

    /// "Add and continue": save the line ssh appended to the session file, once.
    private func persistAcceptedHostKeys() {
        let save = state.withLock { state -> Bool in
            guard state.hostKeyDecision == .trustAndSave, !state.knownHostsSaved else { return false }
            state.knownHostsSaved = true
            return true
        }
        guard save else { return }
        let accepted = knownHosts.acceptedEntries()
        guard !accepted.isEmpty else { return }
        let store = store
        Task.detached { try? await store.save(accepted) }
    }

    private func handleLogLine(_ line: String) {
        let subscribers = state.withLock { state -> [AsyncStream<String>.Continuation] in
            state.logLines.append(line)
            if state.logLines.count > Self.maxLogLines { state.logLines.removeFirst(state.logLines.count - Self.maxLogLines) }
            return Array(state.logSubscribers.values)
        }
        subscribers.forEach { $0.yield(line) }
        switch LogAnalyzer.event(for: line) {
        case let .stage(stage)?: advance(to: stage)
        case let .exitStatus(code)?: state.withLock { $0.exitStatusFromLog = code }
        case .muxAttempt?, nil: break
        }
    }

    private func handleOutput(_ bytes: [UInt8]) {
        state.withLock { state in
            state.tail.append(contentsOf: bytes)
            if state.tail.count > Self.tailBytes { state.tail.removeFirst(state.tail.count - Self.tailBytes) }
        }
        outputSink.yield(bytes)
        sendStartupCommandIfArmed()
    }

    /// Types the startup command exactly once, after authentication and the first output.
    func sendStartupCommandIfArmed() {
        guard let command = request.startupCommand, !command.isEmpty else { return }
        let send = state.withLock { state -> Bool in
            guard state.startupArmed, !state.startupSent, !state.stage.isFinal else { return false }
            state.startupSent = true
            state.startupArmed = false
            return true
        }
        if send { write(Array((command + "\n").utf8)) }
    }

    // MARK: - Exit

    private func processExited(_ exit: ProcessExit) {
        guard let pipe = log.withLock({ $0 }) else {
            finalize(exit)
            return
        }
        pipe.finish { [weak self] in self?.finalize(exit) }
    }

    private func finalize(_ exit: ProcessExit) {
        let tailLines = state.withLock { state in
            lossyUTF8(state.tail).replacingOccurrences(of: "\r", with: "")
                .split(separator: "\n").map(String.init)
        }
        let snapshot = state.withLock { $0 }
        let final = Self.finalStage(
            exit: exit, state: snapshot, lines: snapshot.logLines + tailLines, request: request, knownHosts: knownHosts
        )
        let (stageSubs, logSubs, waiters) = state.withLock { state in
            state.stage = final
            defer {
                state.stageSubscribers = [:]
                state.logSubscribers = [:]
                state.finishWaiters = []
            }
            return (Array(state.stageSubscribers.values), Array(state.logSubscribers.values), state.finishWaiters)
        }
        stageSubs.forEach {
            $0.yield(final)
            $0.finish()
        }
        logSubs.forEach { $0.finish() }
        outputSink.finish()
        log.withLock { $0 = nil }
        let action = cleanupAction.withLock { action in
            defer { action = nil }
            return action
        }
        action?()
        waiters.forEach { $0.resume(returning: final) }
    }

    static func finalStage(
        exit: ProcessExit, state: State, lines: [String], request: ConnectionRequest, knownHosts: KnownHostsFile?
    ) -> SessionStage {
        if state.disconnectRequested { return .closed(exitCode: state.exitStatusFromLog ?? exit.exitCode) }
        if state.hostKeyDecision == .reject { return .failed(.hostKeyRejected) }
        if state.cancelled { return .failed(.cancelled) }
        if let status = state.exitStatusFromLog { return .closed(exitCode: status) }
        if let code = exit.exitCode, code != 255 { return .closed(exitCode: code) }
        let context = LogAnalyzer.Context(
            host: request.host, port: request.port, wasAuthenticated: state.stage.rank >= SessionStage.authenticated.rank,
            legacyEnabled: request.legacyAlgorithms, knownHosts: knownHosts, exitCode: exit.exitCode
        )
        let failure = LogAnalyzer.classify(lines, context)
        return .failed(failure)
    }

    /// The user cancelled a prompt: ssh would only ask again, so terminate it.
    func cancelByUser() {
        state.withLock { $0.cancelled = true }
        process.withLock { $0?.signal(SIGTERM) }
    }
}
