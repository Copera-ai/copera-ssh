import Foundation

/// The byte channel of a terminal session: PTY output, keyboard input, window size.
public protocol PTYChannel: Sendable {
    /// PTY output. Single consumer (the terminal view); finishes when ssh exits.
    var output: AsyncStream<[UInt8]> { get }
    func write(_ bytes: [UInt8])
    func resize(cols: Int, rows: Int)
}

/// One running connection.
public protocol Session: PTYChannel, AnyObject {
    var id: UUID { get }
    var stage: SessionStage { get }
    /// Current stage first, then every change; finishes after the final stage.
    func stageUpdates() -> AsyncStream<SessionStage>
    /// ssh's `-v` log so far (for "Show logs"). Never contains prompt answers.
    var logLines: [String] { get }
    /// New log lines as they arrive; finishes when the session ends.
    func logUpdates() -> AsyncStream<String>
    /// The ControlMaster socket SFTP can ride on (nil when multiplexing is off).
    var controlPath: String? { get }
    /// Ends the connection (SIGHUP, then SIGKILL after a grace period) and waits for it.
    func disconnect() async
    /// Waits for the final stage. Cancelling the waiting task disconnects the session.
    func waitUntilFinished() async -> SessionStage
}

/// Opens connections. `OpenSSHTransport` drives `/usr/bin/ssh`; a libssh2 implementation could
/// replace it behind this protocol.
public protocol Transport: Sendable {
    /// Spawns the connection and returns at once; follow `stageUpdates()`. Throws only when the
    /// connection can't be started (helpers missing, key can't be loaded, passphrase cancelled).
    func connect(_ request: ConnectionRequest) async throws(SSHFailure) -> any Session
}
