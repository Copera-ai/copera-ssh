import Foundation
@testable import SSHTransport
import Testing

/// PEM / PKCS#8 / DER imports, cross-checked with `ssh-keygen -m PEM|PKCS8` and the system `openssl`
/// (LibreSSL) at test time.
@Suite("PEM key formats vs ssh-keygen / openssl")
struct PEMKeyInteropTests {
    private typealias Support = KeyTestSupport

    struct ConvertCase: Sendable, CustomStringConvertible {
        let type: String
        let bits: Int?
        let mode: String
        let passphrase: String
        let format: PrivateKeyFormat
        var description: String { "\(type)\(bits.map { "-\($0)" } ?? "") \(mode)\(passphrase.isEmpty ? "" : " encrypted")" }
    }

    static let convertCases: [ConvertCase] = ["", KeyTestSupport.testPassphrase].flatMap { pass in
        [
            ConvertCase(type: "rsa", bits: 2048, mode: "PEM", passphrase: pass, format: .pkcs1),
            ConvertCase(type: "ecdsa", bits: 256, mode: "PEM", passphrase: pass, format: .sec1),
            ConvertCase(type: "ecdsa", bits: 521, mode: "PEM", passphrase: pass, format: .sec1),
            ConvertCase(type: "rsa", bits: 2048, mode: "PKCS8", passphrase: pass, format: .pkcs8),
            ConvertCase(type: "ecdsa", bits: 384, mode: "PKCS8", passphrase: pass, format: .pkcs8),
        ]
    }

    /// `ssh-keygen -p -m PEM|PKCS8` rewrites an OpenSSH key; we must recover the very same key.
    @Test(arguments: convertCases)
    func sshKeygenConversions(_ item: ConvertCase) throws {
        let dir = try Support.makeTempDirectory()
        defer { Support.cleanup(dir) }
        let original = try ParsedPrivateKey.parse(Support.keygen(type: item.type, bits: item.bits, in: dir)).decrypt(passphrase: nil)
        let result = try Support.run(Support.sshKeygen, ["-q", "-p", "-N", item.passphrase, "-m", item.mode, "-f", "id"], in: dir)
        #expect(result.status == 0, "\(result.stderr)")
        let text = try String(contentsOf: dir.appendingPathComponent("id"), encoding: .utf8)
        let parsed = try ParsedPrivateKey.parse(text)
        #expect(parsed.format == item.format)
        #expect(parsed.isEncrypted == !item.passphrase.isEmpty)
        if parsed.isEncrypted {
            #expect(throws: SSHKeyError.passphraseRequired) { try parsed.decrypt(passphrase: nil) }
            #expect(throws: SSHKeyError.wrongPassphrase) { try parsed.decrypt(passphrase: "wrong passphrase") }
        }
        let key = try parsed.decrypt(passphrase: item.passphrase)
        #expect(key.publicKeyBlob == original.publicKeyBlob)
        #expect(key.privateFields == original.privateFields)
        #expect(key.comment.isEmpty) // PEM carries no comment
    }

    struct OpenSSLCase: Sendable, CustomStringConvertible {
        let name: String
        /// Shell-free argument lists run in order; `$PASS` is replaced by the test passphrase.
        let steps: [[String]]
        let file: String
        let format: PrivateKeyFormat
        let encrypted: Bool
        let binary: Bool
        var description: String { name }
    }

    static let openSSLCases: [OpenSSLCase] = [
        OpenSSLCase(name: "PKCS#1 AES-256-CBC", steps: [["genrsa", "-aes256", "-passout", "pass:$PASS", "-out", "k.pem", "2048"]],
                    file: "k.pem", format: .pkcs1, encrypted: true, binary: false),
        OpenSSLCase(name: "PKCS#1 DES-EDE3-CBC",
                    steps: [["genrsa", "-out", "plain.pem", "2048"], ["rsa", "-in", "plain.pem", "-des3", "-passout", "pass:$PASS", "-out", "k.pem"]],
                    file: "k.pem", format: .pkcs1, encrypted: true, binary: false),
        OpenSSLCase(name: "SEC1 with EC PARAMETERS", steps: [["ecparam", "-name", "secp384r1", "-genkey", "-out", "k.pem"]],
                    file: "k.pem", format: .sec1, encrypted: false, binary: false),
        OpenSSLCase(name: "SEC1 AES-128-CBC",
                    steps: [["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", "plain.pem"],
                            ["ec", "-in", "plain.pem", "-aes128", "-passout", "pass:$PASS", "-out", "k.pem"]],
                    file: "k.pem", format: .sec1, encrypted: true, binary: false),
        OpenSSLCase(name: "PKCS#8 PBES2 AES-256 / HMAC-SHA1",
                    steps: [["genrsa", "-out", "plain.pem", "2048"],
                            ["pkcs8", "-topk8", "-v2", "aes-256-cbc", "-in", "plain.pem",
                             "-passout", "pass:$PASS", "-out", "k.pem"]],
                    file: "k.pem", format: .pkcs8, encrypted: true, binary: false),
        OpenSSLCase(name: "PKCS#8 PBES2 3DES DER",
                    steps: [["ecparam", "-name", "secp521r1", "-genkey", "-noout", "-out", "plain.pem"],
                            ["pkcs8", "-topk8", "-v2", "des3", "-in", "plain.pem", "-outform", "DER", "-passout", "pass:$PASS", "-out", "k.der"]],
                    file: "k.der", format: .pkcs8, encrypted: true, binary: true),
        OpenSSLCase(name: "PKCS#8 unencrypted DER",
                    steps: [["genrsa", "-out", "plain.pem", "2048"], ["pkcs8", "-topk8", "-nocrypt", "-in", "plain.pem", "-outform", "DER", "-out", "k.der"]],
                    file: "k.der", format: .pkcs8, encrypted: false, binary: true),
        OpenSSLCase(name: "PKCS#1 DER",
                    steps: [["genrsa", "-out", "plain.pem", "2048"], ["rsa", "-in", "plain.pem", "-outform", "DER", "-out", "k.der"]],
                    file: "k.der", format: .pkcs1, encrypted: false, binary: true),
    ]

    @Test(.enabled(if: KeyTestSupport.hasOpenSSL), arguments: openSSLCases)
    func openSSLFormats(_ item: OpenSSLCase) throws {
        let dir = try Support.makeTempDirectory()
        defer { Support.cleanup(dir) }
        for step in item.steps {
            let arguments = step.map { $0.replacingOccurrences(of: "$PASS", with: Support.testPassphrase) }
            let result = try Support.run(Support.openssl, arguments, in: dir)
            #expect(result.status == 0, "\(result.stderr)")
        }
        let data = try Data(contentsOf: dir.appendingPathComponent(item.file))
        let parsed = try ParsedPrivateKey.parse(data: data)
        #expect(parsed.format == item.format)
        #expect(parsed.isEncrypted == item.encrypted)
        if item.encrypted {
            #expect(throws: SSHKeyError.wrongPassphrase) { try parsed.decrypt(passphrase: "wrong passphrase") }
        }
        let key = try parsed.decrypt(passphrase: Support.testPassphrase)
        // ssh-keygen derives the public key from the same file (PEM files only; it cannot read DER).
        if !item.binary {
            let line = try Support.publicLine(ofPrivateKey: String(bytes: data, encoding: .utf8) ?? "",
                                              passphrase: item.encrypted ? Support.testPassphrase : nil, in: dir)
            #expect(publicKeyCore(line) == publicKeyCore(key.authorizedKeysLine))
        }
        // And whatever we import, the OpenSSH export is accepted by ssh-keygen.
        let exported = try key.openSSHText()
        #expect(try publicKeyCore(Support.publicLine(ofPrivateKey: exported, in: dir)) == publicKeyCore(key.authorizedKeysLine))
    }

    /// RFC 8410 Ed25519 PKCS#8 (no local tool writes it): built from a generated key's seed.
    @Test func ed25519PKCS8() throws {
        let key = try SSHPrivateKey.generate(.ed25519)
        let seed = Array(key.privateFields.bytes[(4 + 32 + 4) ..< (4 + 32 + 4 + 32)])
        let der = Support.hex("302e020100300506032b657004220420") + seed
        let pem = PEMArmor.encode(label: "PRIVATE KEY", body: der)
        let parsed = try ParsedPrivateKey.parse(pem)
        #expect(parsed.format == .pkcs8)
        #expect(try parsed.decrypt(passphrase: nil).publicKeyBlob == key.publicKeyBlob)
        #expect(try ParsedPrivateKey.parse(data: Data(der)).decrypt(passphrase: nil).publicKeyBlob == key.publicKeyBlob)
    }

    @Test func publicKeyIsRejectedWithAHelpfulError() throws {
        let line = try SSHPrivateKey.generate(.ed25519, comment: "x").authorizedKeysLine
        #expect(throws: SSHKeyError.invalidFormat("this is a public key; the private key is needed")) { try ParsedPrivateKey.parse(line) }
    }

    @Test func unsupportedLegacyCipherIsTyped() {
        let pem = "-----BEGIN RSA PRIVATE KEY-----\nProc-Type: 4,ENCRYPTED\nDEK-Info: DES-CBC,0011223344556677\n\nAAAA\n-----END RSA PRIVATE KEY-----\n"
        #expect(throws: SSHKeyError.unsupportedCipher("DES-CBC")) { try ParsedPrivateKey.parse(pem) }
    }
}
