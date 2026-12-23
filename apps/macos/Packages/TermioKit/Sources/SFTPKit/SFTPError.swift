import Darwin
import Foundation

/// Every failure SFTPKit reports. Server status codes map to the first eight cases.
public enum SFTPError: Error, Sendable, Equatable, CustomStringConvertible {
    /// SSH_FX_EOF (1) where data was required.
    case endOfFile
    /// SSH_FX_NO_SUCH_FILE (2).
    case noSuchFile(String)
    /// SSH_FX_PERMISSION_DENIED (3).
    case permissionDenied(String)
    /// SSH_FX_FAILURE (4): the server's generic error (target exists, directory not empty...).
    case failure(String)
    /// SSH_FX_BAD_MESSAGE (5), or a reply we could not parse.
    case badMessage(String)
    /// SSH_FX_NO_CONNECTION (6) / SSH_FX_CONNECTION_LOST (7) reported by the server.
    case noConnection(String)
    /// SSH_FX_OP_UNSUPPORTED (8), or an extension the server does not offer.
    case unsupported(String)
    /// Any other status code.
    case status(code: UInt32, message: String)
    /// A reply of a type that does not answer the request.
    case unexpectedPacket(UInt8)
    /// The stream ended: ssh exited, the master died, auth failed. Offer "Reconnect".
    case connectionLost(exitStatus: Int32?, stderr: String)
    /// ssh could not be started (errno from posix_spawn).
    case spawnFailed(Int32)
    /// A local file-system call failed.
    case local(operation: String, errno: Int32)
    /// The destination exists and the conflict policy said not to replace it.
    case destinationExists(String)
    /// The client was closed.
    case closed

    /// Maps an SSH_FX_* status (code 0 is not an error and must not reach this).
    public static func fromStatus(_ code: UInt32, message: String) -> SFTPError {
        switch code {
        case 1: .endOfFile
        case 2: .noSuchFile(message)
        case 3: .permissionDenied(message)
        case 4: .failure(message)
        case 5: .badMessage(message)
        case 6, 7: .noConnection(message)
        case 8: .unsupported(message)
        default: .status(code: code, message: message)
        }
    }

    public static func localError(_ operation: String, _ code: Int32 = errno) -> SFTPError {
        .local(operation: operation, errno: code)
    }

    public var description: String {
        switch self {
        case .endOfFile: "Unexpected end of file"
        case let .noSuchFile(msg): "No such file" + Self.suffix(msg)
        case let .permissionDenied(msg): "Permission denied" + Self.suffix(msg)
        case let .failure(msg): msg.isEmpty ? "The server reported a failure" : msg
        case let .badMessage(msg): "Bad message" + Self.suffix(msg)
        case let .noConnection(msg): "No connection" + Self.suffix(msg)
        case let .unsupported(msg): "Not supported by the server" + Self.suffix(msg)
        case let .status(code, msg): "SFTP status \(code)" + Self.suffix(msg)
        case let .unexpectedPacket(type): "Unexpected SFTP packet type \(type)"
        case let .connectionLost(status, stderr):
            "Connection lost (ssh exit \(status.map(String.init) ?? "?"))"
                + Self.suffix(stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        case let .spawnFailed(code): "Could not start ssh: \(String(cString: strerror(code)))"
        case let .local(operation, code): "\(operation): \(String(cString: strerror(code)))"
        case let .destinationExists(path): "\(path) already exists"
        case .closed: "The SFTP session is closed"
        }
    }

    /// True when the session is gone and only a reconnect helps.
    public var isConnectionLoss: Bool {
        switch self {
        case .connectionLost, .noConnection, .closed: true
        default: false
        }
    }

    /// Removing a folder failed because something is in it. This version of SFTP has only the plain
    /// failure for that; 18 is from a later one.
    var meansNotEmpty: Bool {
        switch self {
        case .failure, .status(code: 18, message: _): true
        default: false
        }
    }

    private static func suffix(_ msg: String) -> String { msg.isEmpty ? "" : ": \(msg)" }
}
