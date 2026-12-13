import Foundation

/// Something that can open a byte stream to a remote `sftp` subsystem.
///
/// `OpenSSHSubsystemChannel` is the production implementation (ssh over a ControlMaster socket).
/// A live SSH session from `SSHTransport` conforms through a one-line adapter, and tests use pipes
/// to an in-memory server.
public protocol SFTPChannelProvider: Sendable {
    /// Opens a fresh byte stream to the `sftp` subsystem. One stream per `SFTPClient`.
    func openSFTPChannel() async throws -> any SFTPByteStream
}

/// A bidirectional byte stream to an `sftp-server`, usually ssh's stdin/stdout.
public protocol SFTPByteStream: AnyObject, Sendable {
    /// Raw bytes from the server, in order. Finishes or throws when the stream reaches EOF.
    var incoming: AsyncThrowingStream<[UInt8], any Error> { get }
    /// Ordered, non-blocking enqueue of bytes for the server.
    func send(_ bytes: [UInt8])
    /// Closes the server's input (graceful shutdown: sftp-server exits, then ssh).
    func closeInput()
    /// Hard stop (SIGTERM for a process). Idempotent.
    func terminate()
    /// Exit status and the tail of stderr once the stream is gone; nil while it is running.
    var exitInfo: SFTPExitInfo? { get }
}

/// How the process behind a stream ended.
public struct SFTPExitInfo: Sendable, Equatable {
    /// Exit code, or a negative signal number. nil when unknown (no process, or not reaped).
    public var status: Int32?
    /// Last ~4 KiB of stderr.
    public var stderrTail: String

    public init(status: Int32?, stderrTail: String) {
        self.status = status
        self.stderrTail = stderrTail
    }
}
