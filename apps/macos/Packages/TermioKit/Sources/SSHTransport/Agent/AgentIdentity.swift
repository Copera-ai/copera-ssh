import Foundation

/// A decrypted private key that can be loaded into the private agent.
///
/// `SSHPrivateKey` (Keys/) conforms; tests may provide their own.
public protocol AgentIdentity: Sendable {
    /// SSH wire public key blob (what the agent lists and fingerprints hash).
    var publicKeyBlob: Data { get }
    /// `type base64 [comment]` (authorized_keys format); written as the session's IdentityFile so
    /// ssh offers exactly this agent key.
    var publicKeyLine: String { get }
    /// `SSH2_AGENTC_ADD_IDENTITY` (17) body, or `ADD_ID_CONSTRAINED` (25) with a lifetime
    /// constraint when `lifetimeSeconds` is set. Starts with the message type byte, no length prefix.
    func agentAddIdentityMessage(lifetimeSeconds: UInt32?) throws -> Data
}

extension SSHPrivateKey: AgentIdentity {
    public var publicKeyLine: String { authorizedKeysLine }

    public func agentAddIdentityMessage(lifetimeSeconds: UInt32?) throws -> Data {
        let body = SSHAgentRequest.addIdentity(self, lifetime: lifetimeSeconds)
        return body.withUnsafeBytes { Data($0) }
    }
}

extension SessionIdentity {
    /// A key parsed from the vault (Keys/): unencrypted keys load directly; encrypted ones are
    /// unlocked with `passphrase`, then with what the user types.
    public static func parsed(_ key: ParsedPrivateKey, passphrase: String? = nil) throws(SSHKeyError) -> SessionIdentity {
        guard key.isEncrypted else { return .key(try key.decrypt(passphrase: nil)) }
        return .encrypted(passphrase: passphrase) { try key.decrypt(passphrase: $0) }
    }
}
