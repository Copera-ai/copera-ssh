import Darwin
import Foundation

/// A shell-less connection (`ssh -N`, `ControlMaster=yes`, `ControlPersist=no`) that owns a
/// control socket, so SFTPKit can open its subsystem channel with no second authentication
/// (`sharing: .reuseExisting`). It goes through the same askpass, agent, known-hosts, stage and
/// failure flow as a terminal session. The SFTP pane owns it: when it ends, the socket goes away.
public final class ControlConnection: Sendable {
    let session: OpenSSHSession
    private let drain: Task<Void, Never>

    init(session: OpenSSHSession) {
        self.session = session
        // Nothing reads the PTY (there is no shell); keep its stream from buffering.
        let output = session.output
        drain = Task.detached {
            for await _ in output {}
        }
    }

    deinit { drain.cancel() }

    public var id: UUID { session.id }
    /// The socket to pass to SFTPKit (`ControlPath`). Exists once `waitUntilReady()` returns `.shell`.
    public var controlPath: String { session.controlPath ?? "" }
    /// `user@host` and port, for the subsystem command.
    public var destination: String { "\(session.request.username)@\(session.request.host)" }
    public var port: Int { session.request.port }
    public var stage: SessionStage { session.stage }
    public func stageUpdates() -> AsyncStream<SessionStage> { session.stageUpdates() }
    public var logLines: [String] { session.logLines }
    public func logUpdates() -> AsyncStream<String> { session.logUpdates() }
    public var processID: pid_t? { session.processID }

    /// Waits until the control socket accepts clients (returns `.shell`) or the connection ended
    /// (returns the final stage, e.g. `.failed(.authFailed)`).
    public func waitUntilReady(timeout: Duration = .seconds(60)) async -> SessionStage {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            let current = stage
            if current.isFinal { return current }
            if current.rank >= SessionStage.authenticated.rank, isSocketListening() { return .shell }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return stage
    }

    public func disconnect() async { await session.disconnect() }
    public func waitUntilFinished() async -> SessionStage { await session.waitUntilFinished() }

    private func isSocketListening() -> Bool {
        guard let fd = try? UnixSocket.connect(controlPath, timeout: 1) else { return false }
        close(fd)
        return true
    }
}

extension OpenSSHTransport {
    /// Connects with no terminal for the SFTP pane. `responder` overrides `request.prompts`.
    /// `startupCommand` and `multiplexing` are ignored (always its own control socket).
    public func openControlConnection(
        _ request: ConnectionRequest, responder: (any PromptResponder)? = nil
    ) async throws(SSHFailure) -> ControlConnection {
        var request = request
        if let responder { request.prompts = responder }
        request.startupCommand = nil
        request.multiplexing = .owner
        return ControlConnection(session: try await open(request, controlConnection: true))
    }
}
