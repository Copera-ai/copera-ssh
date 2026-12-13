import Darwin
import Foundation

/// Errors from the private agent.
public enum AgentError: Error, Sendable, Equatable, CustomStringConvertible {
    case notRunning
    case startFailed(String)
    case refused(operation: String)
    case io(SystemError)
    case encoding(String)

    public var description: String {
        switch self {
        case .notRunning: "the private ssh-agent is not running"
        case let .startFailed(why): "could not start ssh-agent: \(why)"
        case let .refused(operation): "ssh-agent refused \(operation)"
        case let .io(error): "ssh-agent: \(error)"
        case let .encoding(why): "could not encode the key for the agent: \(why)"
        }
    }
}

/// One request/reply exchange with an agent socket per call. Frames: `u32 len | u8 type | body`.
struct AgentClient: Sendable {
    let socketPath: String

    /// Sends `message` (type byte + body) and returns the reply (type byte + body).
    func exchange(_ message: Data) throws(AgentError) -> [UInt8] {
        let fd: Int32
        do { fd = try UnixSocket.connect(socketPath, timeout: 10) } catch { throw .io(error) }
        defer { close(fd) }
        var frame = SSHWireWriter()
        frame.string(message)
        var bytes = frame.take()
        defer { bytes.wipe() }
        do {
            try UnixSocket.writeAll(fd, bytes)
            var header = SSHWireReader(try UnixSocket.readExactly(fd, 4))
            guard let length = try? header.u32(), length >= 1, length <= 256 * 1024 else {
                throw AgentError.io(.protocolViolation("bad agent reply length"))
            }
            return try UnixSocket.readExactly(fd, Int(length))
        } catch let error as AgentError {
            throw error
        } catch let error as SystemError {
            throw .io(error)
        } catch {
            throw .io(.closed)
        }
    }

    func expectSuccess(_ message: Data, operation: String) throws(AgentError) {
        let reply = try exchange(message)
        guard reply.first == SSHAgentRequest.MessageType.success else { throw .refused(operation: operation) }
    }

    func add(_ identity: any AgentIdentity, lifetimeSeconds: UInt32?) throws(AgentError) {
        let message: Data
        do { message = try identity.agentAddIdentityMessage(lifetimeSeconds: lifetimeSeconds) } catch {
            throw .encoding(String(describing: error))
        }
        try expectSuccess(message, operation: "add identity")
    }

    func remove(publicKeyBlob: Data) throws(AgentError) {
        try expectSuccess(SSHAgentRequest.removeIdentity(publicKeyBlob: publicKeyBlob), operation: "remove identity")
    }

    func removeAll() throws(AgentError) {
        try expectSuccess(SSHAgentRequest.removeAllIdentities, operation: "remove all identities")
    }

    /// Public key blobs and comments the agent holds.
    func identities() throws(AgentError) -> [(blob: Data, comment: String)] {
        let reply = try exchange(SSHAgentRequest.requestIdentities)
        do {
            return try SSHAgentRequest.parseIdentitiesAnswer(Data(reply)).map { ($0.publicKeyBlob, $0.comment) }
        } catch {
            throw .refused(operation: "list identities")
        }
    }
}
