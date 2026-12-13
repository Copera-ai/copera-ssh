import CryptoKit
import Foundation

/// PuTTY private key files, versions 2 and 3 (PuTTY manual, appendix C).
///
/// v2: aes256-cbc key = (SHA-1(u32 0 ‖ pass) ‖ SHA-1(u32 1 ‖ pass))[0..<32], IV zero;
///     MAC = HMAC-SHA-1, key SHA-1("putty-private-key-file-mac-key" ‖ pass).
/// v3: Argon2{d,i,id}(pass, salt) → 80 bytes = cipher key(32) ‖ IV(16) ‖ MAC key(32); unencrypted → empty MAC key;
///     MAC = HMAC-SHA-256.
/// Both MACs cover string(alg) ‖ string(encryption) ‖ string(comment) ‖ string(public) ‖ string(private plaintext).
enum PPKKeyFormat {
    struct File: Sendable {
        let version: Int
        let algorithmName: String
        let encryption: String
        let comment: String
        let publicBlob: [UInt8]
        let privateBlob: [UInt8]
        let mac: [UInt8]
        let argon2: Argon2.Parameters?
        let argon2Salt: [UInt8]

        var isEncrypted: Bool { encryption != "none" }
    }

    static func isPPK(_ text: String) -> Bool {
        text.drop { $0.isWhitespace }.hasPrefix("PuTTY-User-Key-File-")
    }

    static func parse(_ text: String) throws -> File {
        let lines = text.split { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }.map { String($0).trimmingCharacters(in: .whitespaces) }
        var cursor = 0
        func field(_ name: String) throws -> String {
            guard cursor < lines.count, let colon = lines[cursor].firstIndex(of: ":"),
                  lines[cursor][..<colon] == name
            else { throw SSHKeyError.invalidFormat("PuTTY key: expected \(name)") }
            defer { cursor += 1 }
            return lines[cursor][lines[cursor].index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        func base64Lines() throws -> [UInt8] {
            guard let count = Int(try field(name(for: cursor))), count >= 0, count <= 4096, cursor + count <= lines.count else {
                throw SSHKeyError.invalidFormat("PuTTY key: bad line count")
            }
            defer { cursor += count }
            guard let data = Data(base64Encoded: lines[cursor ..< cursor + count].joined()) else {
                throw SSHKeyError.invalidFormat("PuTTY key: bad base64")
            }
            return [UInt8](data)
        }
        func name(for index: Int) -> String {
            guard index < lines.count, let colon = lines[index].firstIndex(of: ":") else { return "" }
            return String(lines[index][..<colon])
        }

        guard let first = lines.first, first.hasPrefix("PuTTY-User-Key-File-") else {
            throw SSHKeyError.invalidFormat("not a PuTTY key")
        }
        let versionText = name(for: 0).dropFirst("PuTTY-User-Key-File-".count)
        guard let version = Int(versionText), version == 2 || version == 3 else {
            throw SSHKeyError.invalidFormat("PuTTY key file version \(versionText) is not supported (only 2 and 3)")
        }
        let algorithmName = try field(name(for: 0))
        let encryption = try field("Encryption")
        guard encryption == "none" || encryption == "aes256-cbc" else { throw SSHKeyError.unsupportedCipher(encryption) }
        let comment = try field("Comment")
        guard name(for: cursor) == "Public-Lines" else { throw SSHKeyError.invalidFormat("PuTTY key: expected Public-Lines") }
        let publicBlob = try base64Lines()
        var argon2: Argon2.Parameters?
        var salt: [UInt8] = []
        if version == 3, encryption != "none" {
            let variant: Argon2.Variant = switch try field("Key-Derivation") {
            case "Argon2d": .argon2d
            case "Argon2i": .argon2i
            case "Argon2id": .argon2id
            default: throw SSHKeyError.unsupportedPPKv3Encryption
            }
            guard let memory = Int(try field("Argon2-Memory")), let passes = Int(try field("Argon2-Passes")),
                  let lanes = Int(try field("Argon2-Parallelism")), let saltBytes = PEMKeyFormat.hexBytes(try field("Argon2-Salt"))
            else { throw SSHKeyError.invalidFormat("PuTTY key: bad Argon2 parameters") }
            argon2 = Argon2.Parameters(variant: variant, memoryKiB: memory, passes: passes, lanes: lanes, tagLength: 80)
            salt = saltBytes
        }
        guard name(for: cursor) == "Private-Lines" else { throw SSHKeyError.invalidFormat("PuTTY key: expected Private-Lines") }
        let privateBlob = try base64Lines()
        guard let mac = PEMKeyFormat.hexBytes(try field("Private-MAC")), mac.count == (version == 2 ? 20 : 32) else {
            throw SSHKeyError.invalidFormat("PuTTY key: bad Private-MAC")
        }
        return File(version: version, algorithmName: algorithmName, encryption: encryption, comment: comment,
                    publicBlob: publicBlob, privateBlob: privateBlob, mac: mac, argon2: argon2, argon2Salt: salt)
    }

    static func decrypt(_ file: File, passphrase: String?) throws -> SSHPrivateKey {
        guard SSHKeyAlgorithm(rawValue: file.algorithmName) != nil else { throw SSHKeyError.unsupportedAlgorithm(file.algorithmName) }
        let pass = file.isEncrypted ? Array((passphrase ?? "").utf8) : []
        if file.isEncrypted, pass.isEmpty { throw SSHKeyError.passphraseRequired }
        var keys = try deriveKeys(file, passphrase: pass)
        defer {
            keys.cipherKey.wipe()
            keys.macKey.wipe()
        }
        var plain = file.privateBlob
        if file.isEncrypted {
            guard !plain.isEmpty, plain.count % 16 == 0 else { throw SSHKeyError.invalidFormat("PuTTY key: private blob not block aligned") }
            plain = try KeyCipher.cbc(.aes, decrypt: true, key: keys.cipherKey, iv: keys.iv, data: file.privateBlob)
        }
        defer { plain.wipe() }
        let expected = mac(file, privatePlaintext: plain, key: keys.macKey)
        guard constantTimeEqual(expected, file.mac) else {
            throw file.isEncrypted ? SSHKeyError.wrongPassphrase : SSHKeyError.integrityCheckFailed
        }
        return try decode(algorithmName: file.algorithmName, publicBlob: file.publicBlob, privateBlob: plain, comment: file.comment)
    }

    struct DerivedKeys {
        var cipherKey: [UInt8]
        var iv: [UInt8]
        var macKey: [UInt8]
    }

    static func deriveKeys(_ file: File, passphrase: [UInt8]) throws -> DerivedKeys {
        if file.version == 2 {
            let macKey = [UInt8](Insecure.SHA1.hash(data: Array("putty-private-key-file-mac-key".utf8) + passphrase))
            guard file.isEncrypted else { return DerivedKeys(cipherKey: [], iv: [], macKey: macKey) }
            let first = [UInt8](Insecure.SHA1.hash(data: [0, 0, 0, 0] + passphrase))
            let second = [UInt8](Insecure.SHA1.hash(data: [0, 0, 0, 1] + passphrase))
            return DerivedKeys(cipherKey: Array((first + second)[0 ..< 32]), iv: [UInt8](repeating: 0, count: 16), macKey: macKey)
        }
        guard file.isEncrypted else { return DerivedKeys(cipherKey: [], iv: [], macKey: []) }
        guard let parameters = file.argon2 else { throw SSHKeyError.unsupportedPPKv3Encryption }
        var output = try Argon2.hash(password: passphrase, salt: file.argon2Salt, parameters: parameters)
        defer { output.wipe() }
        return DerivedKeys(cipherKey: Array(output[0 ..< 32]), iv: Array(output[32 ..< 48]), macKey: Array(output[48 ..< 80]))
    }

    static func mac(_ file: File, privatePlaintext: [UInt8], key: [UInt8]) -> [UInt8] {
        var writer = SSHWireWriter()
        writer.string(file.algorithmName)
        writer.string(file.encryption)
        writer.string(file.comment)
        writer.string(file.publicBlob)
        writer.string(privatePlaintext)
        defer { writer.wipe() }
        let symmetric = SymmetricKey(data: key)
        if file.version == 2 {
            return [UInt8](HMAC<Insecure.SHA1>.authenticationCode(for: writer.bytes, using: symmetric))
        }
        return [UInt8](HMAC<SHA256>.authenticationCode(for: writer.bytes, using: symmetric))
    }

    /// Converts PuTTY's public + private blobs to our key components (trailing bytes are padding).
    static func decode(algorithmName: String, publicBlob: [UInt8], privateBlob: [UInt8], comment: String) throws -> SSHPrivateKey {
        guard let algorithm = SSHKeyAlgorithm(rawValue: algorithmName) else { throw SSHKeyError.unsupportedAlgorithm(algorithmName) }
        var pub = SSHWireReader(publicBlob)
        var priv = SSHWireReader(privateBlob)
        guard try pub.text() == algorithmName else { throw SSHKeyError.invalidKey("public key type does not match the header") }
        let components: KeyComponents
        switch algorithm {
        case .rsa:
            let e = try pub.mpint()
            let n = try pub.mpint()
            let d = try priv.mpint()
            let p = try priv.mpint()
            let q = try priv.mpint()
            components = try .rsa(RSAComponents(n: n, e: e, d: d, iqmp: priv.mpint(), p: p, q: q))
        case .ecdsaP256, .ecdsaP384, .ecdsaP521:
            guard try pub.text() == algorithm.curveName else { throw SSHKeyError.invalidKey("ECDSA curve mismatch") }
            components = try .ecdsa(algorithm, d: priv.mpint(), publicPoint: pub.string())
        case .ed25519:
            let publicKey = try pub.string()
            var raw = try priv.string()
            defer { raw.wipe() }
            components = .ed25519(seed: try ed25519Seed(raw, publicKey: publicKey), publicKey: publicKey)
        }
        guard pub.isAtEnd else { throw SSHKeyError.invalidKey("trailing data in public key") }
        return try SSHPrivateKey(components: components, comment: comment)
    }

    /// PuTTY writes the 32-byte Ed25519 private key as a string; the manual calls it an mpint. Accept
    /// either byte order and leading-zero form, and keep the one that reproduces the public key.
    private static func ed25519Seed(_ raw: [UInt8], publicKey: [UInt8]) throws -> [UInt8] {
        guard let padded = try? fixedWidth(raw, size: 32) else { throw SSHKeyError.invalidKey("ed25519 private key size") }
        var candidates = [padded, Array(padded.reversed())]
        if raw.count == 32 { candidates.insert(raw, at: 0) }
        for candidate in candidates where (try? SSHPrivateKey.ed25519Public(seed: candidate)) == publicKey {
            return candidate
        }
        throw SSHKeyError.invalidKey("ed25519 private key does not match its public key")
    }
}
