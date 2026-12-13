import Foundation
@testable import SSHTransport
import Testing

@Suite("ssh-agent identity encoding")
struct AgentEncodingTests {
    private typealias Support = KeyTestSupport

    /// Decodes an ADD_IDENTITY body back into its parts (draft-miller-ssh-agent §3.2).
    private struct Decoded {
        let type: UInt8
        let comment: String
        let rest: [UInt8]
    }

    private func decode(_ body: SecretBytes, algorithm: SSHKeyAlgorithm) throws -> Decoded {
        var reader = SSHWireReader(body.bytes)
        let type = try reader.u8()
        #expect(try reader.text() == algorithm.rawValue)
        let fieldCount = switch algorithm {
        case .ed25519: 2
        case .ecdsaP256, .ecdsaP384, .ecdsaP521: 3
        case .rsa: 6
        }
        for _ in 0 ..< fieldCount { _ = try reader.string() }
        return Decoded(type: type, comment: try reader.text(), rest: reader.rest())
    }

    @Test(arguments: SSHKeyGenerationType.allCases)
    func addIdentityLayout(_ type: SSHKeyGenerationType) throws {
        let key = try SSHPrivateKey.generate(type, comment: "agent@test")
        let plain = try decode(SSHAgentRequest.addIdentity(key), algorithm: key.algorithm)
        #expect(plain.type == 17)
        #expect(plain.comment == "agent@test")
        #expect(plain.rest.isEmpty)

        let constrained = try decode(SSHAgentRequest.addIdentity(key, lifetime: 300, confirm: true), algorithm: key.algorithm)
        #expect(constrained.type == 25)
        #expect(constrained.rest == [1, 0, 0, 1, 0x2C, 2])
    }

    @Test func ed25519FieldsArePublicAndSeedPlusPublic() throws {
        let key = try SSHPrivateKey.generate(.ed25519)
        var reader = SSHWireReader(SSHAgentRequest.addIdentity(key).bytes)
        _ = try reader.u8()
        _ = try reader.text()
        let pk = try reader.string()
        let sk = try reader.string()
        #expect(pk.count == 32)
        #expect(sk.count == 64)
        #expect(Array(sk[32...]) == pk)
    }

    @Test func removeAndFraming() throws {
        let key = try SSHPrivateKey.generate(.ecdsaP256)
        let remove = SSHAgentRequest.removeIdentity(publicKeyBlob: key.publicKeyBlob)
        #expect(remove.first == 18)
        #expect(remove.count == 1 + 4 + key.publicKeyBlob.count)
        #expect(SSHAgentRequest.removeAllIdentities == Data([19]))
        #expect(SSHAgentRequest.frame(Data([19])) == Data([0, 0, 0, 1, 19]))
        let body = SSHAgentRequest.addIdentity(key)
        let framed = SSHAgentRequest.frame(body)
        #expect(framed.count == body.count + 4)
        #expect(Array(framed.bytes.prefix(4)) == bigEndianBytes(UInt32(body.count)))
    }

    @Test func parseIdentitiesAnswer() throws {
        var writer = SSHWireWriter()
        writer.u8(12)
        writer.u32(1)
        writer.string([1, 2, 3])
        writer.string("c")
        let identities = try SSHAgentRequest.parseIdentitiesAnswer(Data(writer.bytes))
        #expect(identities.count == 1)
        #expect(identities[0].publicKeyBlob == Data([1, 2, 3]))
        #expect(identities[0].comment == "c")
        #expect(throws: SSHKeyError.self) { try SSHAgentRequest.parseIdentitiesAnswer(Data([12, 0, 0, 0, 2])) }
    }

    // MARK: - Live: a private ssh-agent on a temp socket (TERMIO_LIVE_SSH=1)

    @Test(.enabled(if: KeyTestSupport.liveSSH), arguments: [
        ("ed25519", nil), ("ecdsa", 256), ("ecdsa", 384), ("ecdsa", 521), ("rsa", 2048),
    ] as [(String, Int?)])
    func liveAgentListsSameFingerprint(type: String, bits: Int?) throws {
        let dir = try Support.makeTempDirectory()
        defer { Support.cleanup(dir) }
        let agent = try TestAgent(directory: dir)
        defer { agent.stop() }
        let text = try Support.keygen(type: type, bits: bits, passphrase: Support.testPassphrase, extra: ["-a", "2"], in: dir)
        let expected = try Support.fingerprint(ofFile: "id", in: dir)
        let key = try ParsedPrivateKey.parse(text).decrypt(passphrase: Support.testPassphrase)

        #expect(try agent.send(SSHAgentRequest.frame(SSHAgentRequest.addIdentity(key, lifetime: 120))) == [6])
        let listed = try Support.run("/usr/bin/ssh-add", ["-l", "-E", "sha256"], in: dir, extraEnvironment: ["SSH_AUTH_SOCK": agent.socket])
        #expect(listed.stdout.contains(expected), "\(listed.stdout)")
        // The agent can actually sign with the key: ssh-add -T signs and verifies against the public file.
        let usable = try Support.run("/usr/bin/ssh-add", ["-T", "id.pub"], in: dir, extraEnvironment: ["SSH_AUTH_SOCK": agent.socket])
        #expect(usable.status == 0, "\(usable.stderr)")

        #expect(try agent.send(SSHAgentRequest.frame(SSHAgentRequest.removeIdentity(publicKeyBlob: key.publicKeyBlob))) == [6])
        let afterRemove = try Support.run("/usr/bin/ssh-add", ["-l"], in: dir, extraEnvironment: ["SSH_AUTH_SOCK": agent.socket])
        #expect(!afterRemove.stdout.contains(expected))
    }

    @Test(.enabled(if: KeyTestSupport.liveSSH))
    func liveRemoveAllAndConfirmConstraint() throws {
        let dir = try Support.makeTempDirectory()
        defer { Support.cleanup(dir) }
        let agent = try TestAgent(directory: dir)
        defer { agent.stop() }
        let first = try SSHPrivateKey.generate(.ed25519, comment: "one")
        let second = try SSHPrivateKey.generate(.rsa2048, comment: "two")
        #expect(try agent.send(SSHAgentRequest.frame(SSHAgentRequest.addIdentity(first))) == [6])
        #expect(try agent.send(SSHAgentRequest.frame(SSHAgentRequest.addIdentity(second, lifetime: 60, confirm: true))) == [6])
        let answer = try agent.send(SSHAgentRequest.frame(SSHAgentRequest.requestIdentities))
        let identities = try SSHAgentRequest.parseIdentitiesAnswer(Data(answer))
        #expect(Set(identities.map(\.publicKeyBlob)) == [first.publicKeyBlob, second.publicKeyBlob])
        #expect(try agent.send(SSHAgentRequest.frame(SSHAgentRequest.removeAllIdentities)) == [6])
        let empty = try SSHAgentRequest.parseIdentitiesAnswer(Data(agent.send(SSHAgentRequest.frame(SSHAgentRequest.requestIdentities))))
        #expect(empty.isEmpty)
    }
}
