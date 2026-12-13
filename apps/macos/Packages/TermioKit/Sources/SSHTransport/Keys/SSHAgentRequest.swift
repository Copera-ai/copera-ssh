import Foundation

/// ssh-agent protocol message bodies (draft-miller-ssh-agent). A body is `byte type ‖ payload`;
/// on the socket each body is framed by `frame(_:)` as `uint32 length ‖ body`.
public enum SSHAgentRequest {
    public enum MessageType {
        public static let failure: UInt8 = 5
        public static let success: UInt8 = 6
        public static let requestIdentities: UInt8 = 11
        public static let identitiesAnswer: UInt8 = 12
        public static let addIdentity: UInt8 = 17
        public static let removeIdentity: UInt8 = 18
        public static let removeAllIdentities: UInt8 = 19
        public static let addIdentityConstrained: UInt8 = 25
    }

    enum Constraint {
        static let lifetime: UInt8 = 1
        static let confirm: UInt8 = 2
    }

    /// `SSH2_AGENTC_ADD_IDENTITY` (17) or, with a lifetime (seconds) or confirm,
    /// `SSH2_AGENTC_ADD_ID_CONSTRAINED` (25). Body: `string type ‖ key fields ‖ string comment ‖ constraints`.
    /// The result holds private key material.
    public static func addIdentity(_ key: SSHPrivateKey, lifetime: UInt32? = nil, confirm: Bool = false) -> SecretBytes {
        var writer = SSHWireWriter()
        let constrained = lifetime != nil || confirm
        writer.u8(constrained ? MessageType.addIdentityConstrained : MessageType.addIdentity)
        writer.string(key.algorithm.rawValue)
        key.privateFields.withUnsafeBytes { writer.raw($0) }
        writer.string(key.comment)
        if let lifetime {
            writer.u8(Constraint.lifetime)
            writer.u32(lifetime)
        }
        if confirm { writer.u8(Constraint.confirm) }
        var body = writer.take()
        return SecretBytes(consuming: &body)
    }

    /// `SSH2_AGENTC_REMOVE_IDENTITY` (18): `string public key blob`.
    public static func removeIdentity(publicKeyBlob: Data) -> Data {
        var writer = SSHWireWriter()
        writer.u8(MessageType.removeIdentity)
        writer.string([UInt8](publicKeyBlob))
        return Data(writer.bytes)
    }

    /// `SSH2_AGENTC_REMOVE_ALL_IDENTITIES` (19).
    public static let removeAllIdentities = Data([MessageType.removeAllIdentities])

    /// `SSH2_AGENTC_REQUEST_IDENTITIES` (11).
    public static let requestIdentities = Data([MessageType.requestIdentities])

    /// `uint32 length ‖ body`.
    public static func frame(_ body: Data) -> Data {
        var framed = Data(lengthPrefix(body.count))
        framed.append(body)
        return framed
    }

    /// `uint32 length ‖ body`, kept in secret storage.
    public static func frame(_ body: SecretBytes) -> SecretBytes {
        var bytes = lengthPrefix(body.count)
        body.withUnsafeBytes { bytes += $0 }
        return SecretBytes(consuming: &bytes)
    }

    /// Parses an `SSH2_AGENT_IDENTITIES_ANSWER` body (type byte included): `(publicKeyBlob, comment)` pairs.
    public static func parseIdentitiesAnswer(_ body: Data) throws(SSHKeyError) -> [(publicKeyBlob: Data, comment: String)] {
        do {
            var reader = SSHWireReader([UInt8](body))
            guard try reader.u8() == MessageType.identitiesAnswer else { throw SSHKeyError.invalidFormat("not an identities answer") }
            let count = try reader.u32()
            guard count <= 4096 else { throw SSHKeyError.invalidFormat("too many identities") }
            return try (0 ..< count).map { _ in
                (Data(try reader.string()), try reader.lenientText())
            }
        } catch {
            throw SSHKeyError.wrap(error)
        }
    }

    private static func lengthPrefix(_ count: Int) -> [UInt8] {
        bigEndianBytes(UInt32(count))
    }
}
