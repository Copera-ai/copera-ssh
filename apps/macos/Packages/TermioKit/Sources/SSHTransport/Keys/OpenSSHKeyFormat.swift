import Foundation

/// `openssh-key-v1` (OpenSSH PROTOCOL.key):
///
///     "openssh-key-v1\0" ‖ string ciphername ‖ string kdfname ‖ string kdfoptions
///     ‖ uint32 nkeys(=1) ‖ string publickey ‖ string encrypted_section [‖ auth tag]
///     private section = uint32 check ‖ uint32 check ‖ string keytype ‖ <fields> ‖ string comment ‖ 1,2,3… padding
enum OpenSSHKeyFormat {
    static let label = "OPENSSH PRIVATE KEY"
    static let magic = Array("openssh-key-v1".utf8) + [0]
    /// Rounds written by `ssh-keygen` by default (`-a 16`).
    static let defaultRounds = 16
    static let saltLength = 16
    static let lineLength = 70

    struct Cipher {
        enum Mode { case none, ctr, cbc, gcm }
        let name: String
        let mode: Mode
        let keyLength: Int
        let ivLength: Int
        let blockSize: Int
        let authLength: Int

        static func named(_ name: String) throws -> Cipher {
            switch name {
            case "none": Cipher(name: name, mode: .none, keyLength: 0, ivLength: 0, blockSize: 8, authLength: 0)
            case "aes128-ctr": Cipher(name: name, mode: .ctr, keyLength: 16, ivLength: 16, blockSize: 16, authLength: 0)
            case "aes192-ctr": Cipher(name: name, mode: .ctr, keyLength: 24, ivLength: 16, blockSize: 16, authLength: 0)
            case "aes256-ctr": Cipher(name: name, mode: .ctr, keyLength: 32, ivLength: 16, blockSize: 16, authLength: 0)
            case "aes128-cbc": Cipher(name: name, mode: .cbc, keyLength: 16, ivLength: 16, blockSize: 16, authLength: 0)
            case "aes192-cbc": Cipher(name: name, mode: .cbc, keyLength: 24, ivLength: 16, blockSize: 16, authLength: 0)
            case "aes256-cbc": Cipher(name: name, mode: .cbc, keyLength: 32, ivLength: 16, blockSize: 16, authLength: 0)
            case "aes128-gcm@openssh.com": Cipher(name: name, mode: .gcm, keyLength: 16, ivLength: 12, blockSize: 16, authLength: 16)
            case "aes256-gcm@openssh.com": Cipher(name: name, mode: .gcm, keyLength: 32, ivLength: 12, blockSize: 16, authLength: 16)
            default: throw SSHKeyError.unsupportedCipher(name)
            }
        }
    }

    /// Parsed outer structure; the private section is still encrypted when `cipher != none`.
    struct Container: Sendable {
        let cipherName: String
        let salt: [UInt8]
        let rounds: Int
        let publicBlob: [UInt8]
        let encrypted: [UInt8]
        let tag: [UInt8]

        var isEncrypted: Bool { cipherName != "none" }
    }

    static func parseContainer(_ blob: [UInt8]) throws -> Container {
        guard blob.starts(with: magic) else { throw SSHKeyError.invalidFormat("missing openssh-key-v1 magic") }
        var reader = SSHWireReader(Array(blob.dropFirst(magic.count)))
        let cipherName = try reader.text()
        let kdfName = try reader.text()
        var kdfOptions = SSHWireReader(try reader.string())
        let cipher = try Cipher.named(cipherName)
        var salt: [UInt8] = []
        var rounds = 0
        switch (cipher.mode, kdfName) {
        case (.none, "none"):
            break
        case (.none, _):
            throw SSHKeyError.invalidFormat("KDF without cipher")
        case (_, "bcrypt"):
            salt = try kdfOptions.string()
            let value = try kdfOptions.u32()
            guard value >= 1, value <= BCryptPBKDF.maximumRounds else { throw SSHKeyError.unsupportedCipher("bcrypt rounds \(value)") }
            rounds = Int(value)
        default:
            throw SSHKeyError.unsupportedCipher("KDF \(kdfName)")
        }
        let count = try reader.u32()
        guard count == 1 else { throw SSHKeyError.invalidFormat("files with \(count) keys are not supported") }
        let publicBlob = try reader.string()
        let encrypted = try reader.string()
        let tag = try reader.take(cipher.authLength)
        guard !encrypted.isEmpty, encrypted.count % cipher.blockSize == 0 else {
            throw SSHKeyError.invalidFormat("private section is not block aligned")
        }
        return Container(cipherName: cipherName, salt: salt, rounds: rounds, publicBlob: publicBlob, encrypted: encrypted, tag: tag)
    }

    static func decrypt(_ container: Container, passphrase: String?) throws -> SSHPrivateKey {
        let cipher = try Cipher.named(container.cipherName)
        var plain: [UInt8]
        if cipher.mode == .none {
            plain = container.encrypted
        } else {
            guard let passphrase, !passphrase.isEmpty else { throw SSHKeyError.passphraseRequired }
            var derived = try BCryptPBKDF.derive(password: Array(passphrase.utf8), salt: container.salt,
                                                 rounds: container.rounds, keyLength: cipher.keyLength + cipher.ivLength)
            defer { derived.wipe() }
            let key = Array(derived[0 ..< cipher.keyLength])
            let iv = Array(derived[cipher.keyLength...])
            switch cipher.mode {
            case .ctr: plain = try KeyCipher.aesCTR(key: key, iv: iv, data: container.encrypted)
            case .cbc: plain = try KeyCipher.cbc(.aes, decrypt: true, key: key, iv: iv, data: container.encrypted)
            case .gcm: plain = try KeyCipher.aesGCMOpen(key: key, iv: iv, ciphertext: container.encrypted, tag: container.tag)
            case .none: plain = []
            }
        }
        defer { plain.wipe() }
        var reader = SSHWireReader(plain)
        let check1 = try reader.u32()
        let check2 = try reader.u32()
        guard check1 == check2 else {
            throw cipher.mode == .none ? SSHKeyError.invalidFormat("check bytes mismatch") : SSHKeyError.wrongPassphrase
        }
        // Comments are free text: decode leniently rather than failing the import.
        let key = try SSHPrivateKey.read(from: &reader) { try $0.lenientText() }
        for (index, byte) in reader.rest().enumerated() where byte != UInt8(truncatingIfNeeded: index + 1) {
            throw SSHKeyError.invalidFormat("bad padding")
        }
        guard [UInt8](key.publicKeyBlob) == container.publicBlob else {
            throw SSHKeyError.invalidKey("public key section does not match the private key")
        }
        return key
    }

    /// Serializes `key` as OpenSSH text; with a passphrase: bcrypt (16 rounds, random salt) + aes256-ctr.
    static func export(_ key: SSHPrivateKey, passphrase: String?, rounds: Int = defaultRounds) throws -> String {
        let encrypt = !(passphrase ?? "").isEmpty
        let cipher = try Cipher.named(encrypt ? "aes256-ctr" : "none")
        let salt = encrypt ? KeyCipher.random(saltLength) : []

        var section = SSHWireWriter()
        let check = KeyCipher.random(4)
        section.raw(check)
        section.raw(check)
        section.string(key.algorithm.rawValue)
        key.privateFields.withUnsafeBytes { section.raw($0) }
        section.string(key.comment)
        var pad: UInt8 = 1
        while section.bytes.count % cipher.blockSize != 0 {
            section.u8(pad)
            pad += 1
        }
        var plain = section.take()
        defer { plain.wipe() }

        var payload = plain
        if encrypt, let passphrase {
            var derived = try BCryptPBKDF.derive(password: Array(passphrase.utf8), salt: salt, rounds: rounds,
                                                 keyLength: cipher.keyLength + cipher.ivLength)
            defer { derived.wipe() }
            payload = try KeyCipher.aesCTR(key: Array(derived[0 ..< 32]), iv: Array(derived[32...]), data: plain)
        }
        var kdfOptions = SSHWireWriter()
        if encrypt {
            kdfOptions.string(salt)
            kdfOptions.u32(UInt32(rounds))
        }
        var outer = SSHWireWriter()
        outer.raw(magic)
        outer.string(cipher.name)
        outer.string(encrypt ? "bcrypt" : "none")
        outer.string(kdfOptions.bytes)
        outer.u32(1)
        outer.string(key.publicKeyBlob)
        outer.string(payload)
        payload.wipe()
        var blob = outer.take()
        defer { blob.wipe() }
        return PEMArmor.encode(label: label, body: blob, lineLength: lineLength)
    }
}

public extension SSHPrivateKey {
    /// OpenSSH private-key text, the form stored in the vault (`docs/E2E.md` §8.2). With a non-empty
    /// passphrase the key is encrypted like `ssh-keygen` does (bcrypt KDF, 16 rounds, aes256-ctr).
    func openSSHText(passphrase: String? = nil) throws(SSHKeyError) -> String {
        do {
            return try OpenSSHKeyFormat.export(self, passphrase: passphrase)
        } catch {
            throw SSHKeyError.wrap(error)
        }
    }
}
