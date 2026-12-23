import Foundation
@testable import SSHTransport
import Testing

/// Truncated, corrupted and random inputs must produce a typed `SSHKeyError`, never a crash.
@Suite("Key parsing robustness")
struct KeyRobustnessTests {
    private typealias Support = KeyTestSupport

    /// Parses and (if needed) decrypts; returns normally or throws `SSHKeyError` — anything else fails.
    private func attempt(_ text: String, passphrase: String? = "pp") {
        do {
            _ = try ParsedPrivateKey.parse(text).decrypt(passphrase: passphrase)
        } catch {
            // Typed throws guarantee SSHKeyError; reaching here without a crash is the point.
            _ = error.description
        }
    }

    private func attempt(data: Data) {
        do {
            _ = try ParsedPrivateKey.parse(data: data).decrypt(passphrase: "pp")
        } catch {
            _ = error.description
        }
    }

    /// One sample per container, all generated in-process.
    private func samples() throws -> [String] {
        let ed = try SSHPrivateKey.generate(.ed25519, comment: "r")
        let ec = try SSHPrivateKey.generate(.ecdsaP384, comment: "r")
        let rsa = try SSHPrivateKey.generate(.rsa2048, comment: "r")
        return [
            try ed.openSSHText(),
            try OpenSSHKeyFormat.export(ec, passphrase: "pp", rounds: 1),
            try rsa.openSSHText(),
            try PPKTestBuilder.build(rsa, version: 2, passphrase: "pp"),
            try PPKTestBuilder.build(ec, version: 3),
            try PPKTestBuilder.build(ed, version: 3, passphrase: "pp", argon2: .init(memoryKiB: 8, passes: 1)),
        ]
    }

    /// Some editors save text files as UTF-16, or put a byte order mark in front.
    @Test(arguments: [
        ([0xEF, 0xBB, 0xBF], String.Encoding.utf8), ([0xFF, 0xFE], .utf16LittleEndian), ([0xFE, 0xFF], .utf16BigEndian)
    ] as [([UInt8], String.Encoding)])
    func filesWithAByteOrderMarkAreRead(mark: [UInt8], encoding: String.Encoding) throws {
        let key = try SSHPrivateKey.generate(.ed25519, comment: "r")
        for text in try [key.openSSHText(), PPKTestBuilder.build(key, version: 3)] {
            let file = try Data(mark) + #require(text.data(using: encoding))
            #expect(try ParsedPrivateKey.parse(data: file).decrypt(passphrase: nil) == key)
        }
    }

    @Test func truncatedTextNeverCrashes() throws {
        for sample in try samples() {
            let characters = Array(sample)
            for length in stride(from: 0, to: characters.count, by: 7) {
                attempt(String(characters[0 ..< length]))
            }
        }
    }

    /// Corrupt the decoded container bytes (not the base64) so every parser layer sees bad data.
    @Test func corruptedBlobsNeverCrash() throws {
        for sample in try samples() where sample.hasPrefix("-----BEGIN") {
            guard let armor = try PEMArmor.blocks(sample).first else { continue }
            var generator = SystemRandomNumberGenerator()
            for index in stride(from: 0, to: armor.body.count, by: 3) {
                var body = armor.body
                body[index] ^= UInt8.random(in: 1 ... 255, using: &generator)
                attempt(PEMArmor.encode(label: armor.label, body: body))
                attempt(PEMArmor.encode(label: armor.label, body: Array(body.prefix(index))))
            }
        }
    }

    @Test func corruptedPPKLinesNeverCrash() throws {
        for sample in try samples() where sample.hasPrefix("PuTTY") {
            let lines = sample.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            for index in lines.indices {
                var mutated = lines
                mutated[index] = String(mutated[index].reversed())
                attempt(mutated.joined(separator: "\n"))
                mutated.remove(at: index)
                attempt(mutated.joined(separator: "\n"))
            }
        }
    }

    @Test func randomBytesAreRejected() {
        var generator = SystemRandomNumberGenerator()
        for length in [0, 1, 2, 15, 64, 300, 2000] {
            for _ in 0 ..< 20 {
                let bytes = (0 ..< length).map { _ in UInt8.random(in: 0 ... 255, using: &generator) }
                attempt(data: Data(bytes))
                attempt(data: Data([0x30, 0x82] + bytes))
                attempt(data: Data(OpenSSHKeyFormat.magic + bytes))
            }
        }
    }

    @Test func typedErrorsForCommonMistakes() {
        #expect(throws: SSHKeyError.invalidFormat("no private key found")) { try ParsedPrivateKey.parse("") }
        #expect(throws: SSHKeyError.invalidFormat("no private key found")) { try ParsedPrivateKey.parse("hello world") }
        #expect(throws: SSHKeyError.invalidFormat("missing -----END OPENSSH PRIVATE KEY----- line")) {
            try ParsedPrivateKey.parse("-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n")
        }
        #expect(throws: SSHKeyError.invalidFormat("bad base64 in OPENSSH PRIVATE KEY block")) {
            try ParsedPrivateKey.parse("-----BEGIN OPENSSH PRIVATE KEY-----\n!!!!\n-----END OPENSSH PRIVATE KEY-----\n")
        }
        #expect(throws: SSHKeyError.unsupportedAlgorithm("ssh-dss")) {
            try ParsedPrivateKey.parse("-----BEGIN DSA PRIVATE KEY-----\nAAAA\n-----END DSA PRIVATE KEY-----\n")
        }
    }

    /// Security-key and DSA OpenSSH keys are reported as unsupported algorithms, not crashes.
    @Test func unsupportedOpenSSHAlgorithm() throws {
        var section = SSHWireWriter()
        section.u32(7)
        section.u32(7)
        section.string("ssh-dss")
        while section.bytes.count % 8 != 0 { section.u8(1) }
        var outer = SSHWireWriter()
        outer.raw(OpenSSHKeyFormat.magic)
        outer.string("none")
        outer.string("none")
        outer.string([UInt8]())
        outer.u32(1)
        outer.string(Array("\0\0\0\u{7}ssh-dss".utf8))
        outer.string(section.bytes)
        let text = PEMArmor.encode(label: OpenSSHKeyFormat.label, body: outer.bytes, lineLength: 70)
        #expect(throws: SSHKeyError.unsupportedAlgorithm("ssh-dss")) { try ParsedPrivateKey.parse(text) }
    }

    @Test func crlfLineEndingsAreAccepted() throws {
        let key = try SSHPrivateKey.generate(.ecdsaP256, comment: "crlf")
        let openSSH = try key.openSSHText().replacingOccurrences(of: "\n", with: "\r\n")
        #expect(try ParsedPrivateKey.parse(openSSH).decrypt(passphrase: nil) == key)
        let ppk = try PPKTestBuilder.build(key, version: 3).replacingOccurrences(of: "\n", with: "\r\n")
        #expect(try ParsedPrivateKey.parse(ppk).decrypt(passphrase: nil) == key)
    }
}
