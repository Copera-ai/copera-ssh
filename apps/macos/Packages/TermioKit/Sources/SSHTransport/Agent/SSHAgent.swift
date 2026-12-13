import Darwin
import Dispatch
import Foundation

/// The app's private `ssh-agent` (one per app run, docs/spikes.md S2).
///
/// Started in command mode with a lifeline: `ssh-agent -a SOCK /bin/sh -c 'echo $SSH_AGENT_PID; exec cat'`.
/// The app holds the write end of `cat`'s stdin; if the app dies, `cat` exits and the agent (which
/// checks its command every 10 s) removes its socket and exits. Never started with `-D`, never the
/// user's agent. Keys go in through the agent protocol from memory; nothing is written to disk.
public actor SSHAgent {
    public let socketPath: String
    private let executable: String
    private var lifeline: Int32 = -1
    private var agentPID: pid_t = 0
    private var commandPID: pid_t = 0
    private var reaper: (any DispatchSourceProcess)?
    private var loaded: Set<Data> = []

    public init(socketPath: String, executable: String = "/usr/bin/ssh-agent") {
        self.socketPath = socketPath
        self.executable = executable
    }

    /// Process ids, for tests and diagnostics: the agent and its lifeline command (`cat`).
    public var processIDs: (agent: pid_t, lifeline: pid_t) { (agentPID, commandPID) }

    /// The agent answers on its socket (a killed agent can linger as a zombie of the lifeline).
    public var isRunning: Bool {
        guard agentPID > 0, kill(agentPID, 0) == 0, let fd = try? UnixSocket.connect(socketPath, timeout: 1) else { return false }
        close(fd)
        return true
    }

    /// Starts the agent if it isn't running (also after it died). Returns the socket path.
    @discardableResult
    public func start() throws(AgentError) -> String {
        if isRunning { return socketPath }
        stopProcesses()
        unlink(socketPath)
        var lifePipe: [Int32] = [0, 0]
        var outPipe: [Int32] = [0, 0]
        guard pipe(&lifePipe) == 0 else { throw .startFailed("pipe") }
        guard pipe(&outPipe) == 0 else {
            lifePipe.forEach { close($0) }
            throw .startFailed("pipe")
        }
        (lifePipe + outPipe).forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
        let argv = [executable, "-a", socketPath, "/bin/sh", "-c", "echo $SSH_AGENT_PID; exec cat"]
        let pid: pid_t
        do {
            pid = try Spawner.spawn(path: executable, argv: argv, environment: Spawner.baseEnvironment()) { actions in
                posix_spawn_file_actions_adddup2(&actions, lifePipe[0], 0)
                posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
                posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
            }
        } catch {
            (lifePipe + outPipe).forEach { close($0) }
            throw .startFailed(error.description)
        }
        close(lifePipe[0])
        close(outPipe[1])
        defer { close(outPipe[0]) }
        lifeline = lifePipe[1]
        commandPID = pid
        watchCommand(pid)
        guard let line = Self.readLine(outPipe[0]), let agent = pid_t(line), agent > 0 else {
            stopProcesses()
            throw .startFailed("no agent pid")
        }
        agentPID = agent
        guard access(socketPath, F_OK) == 0 else {
            stopProcesses()
            throw .startFailed("socket missing")
        }
        return socketPath
    }

    /// Loads a key (`ADD_ID_CONSTRAINED` when a lifetime is given). Starts the agent on demand.
    public func add(_ identity: any AgentIdentity, lifetime: Duration? = nil) throws(AgentError) {
        try start()
        let seconds = lifetime.map { UInt32(clamping: max(1, $0.components.seconds)) }
        try AgentClient(socketPath: socketPath).add(identity, lifetimeSeconds: seconds)
        loaded.insert(identity.publicKeyBlob)
    }

    public func remove(publicKeyBlob: Data) throws(AgentError) {
        guard isRunning else { return }
        try AgentClient(socketPath: socketPath).remove(publicKeyBlob: publicKeyBlob)
        loaded.remove(publicKeyBlob)
    }

    /// Removes every key (vault lock).
    public func removeAll() throws(AgentError) {
        loaded.removeAll()
        guard isRunning else { return }
        try AgentClient(socketPath: socketPath).removeAll()
    }

    /// Public key blobs the agent currently holds.
    public func identities() throws(AgentError) -> [Data] {
        guard isRunning else { throw .notRunning }
        return try AgentClient(socketPath: socketPath).identities().map(\.blob)
    }

    /// Quit: remove all keys, terminate the agent, close the lifeline.
    public func stop() {
        if isRunning { try? AgentClient(socketPath: socketPath).removeAll() }
        stopProcesses()
        unlink(socketPath)
        loaded.removeAll()
    }

    private func stopProcesses() {
        if agentPID > 0 { kill(agentPID, SIGTERM) }
        agentPID = 0
        if lifeline >= 0 { close(lifeline) }
        lifeline = -1
        // `cat` exits on EOF; the process source reaps it.
        if commandPID > 0 { kill(commandPID, SIGTERM) }
        commandPID = 0
    }

    /// Reaps the lifeline command whenever it exits, so it never lingers as a zombie.
    private func watchCommand(_ pid: pid_t) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
        source.setEventHandler {
            source.cancel()
            Spawner.reap(pid)
        }
        source.activate()
        reaper = source
    }

    private static func readLine(_ fd: Int32) -> String? {
        var bytes: [UInt8] = []
        var byte: UInt8 = 0
        while bytes.count < 32 {
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&poller, 1, 5000) > 0 else { break }
            let count = read(fd, &byte, 1)
            if count < 0, errno == EINTR { continue }
            guard count == 1 else { break }
            if byte == UInt8(ascii: "\n") { break }
            bytes.append(byte)
        }
        let text = lossyUTF8(bytes).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }
}
