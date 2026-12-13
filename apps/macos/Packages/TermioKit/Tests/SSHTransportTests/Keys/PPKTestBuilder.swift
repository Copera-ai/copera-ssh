import CryptoKit
import Foundation
@testable import SSHTransport

/// Writes PuTTY PPK v2/v3 files for tests, implemented from the PuTTY manual (appendix C) independently of
/// `PPKKeyFormat` (its own key derivation and MAC code), so the parser is checked against the spec.
/// `puttygen` is not available on the build machine (Homebrew is not allowed), hence hand-built fixtures.
enum PPKTestBuilder {
    struct Argon2Settings {
        var flavour = "Argon2id"
        var variant = Argon2.Variant.argon2id
        var memoryKiB = 64
        var passes = 2
        var lanes = 1
        var salt: [UInt8] = Array(0 ..< 16)
    }

    static func build(_ key: SSHPrivateKey, version: Int, passphrase: String? = nil,
                      argon2: Argon2Settings = Argon2Settings(), padding: [UInt8]? = nil) throws -> String {
        let encrypted = !(passphrase ?? "").isEmpty
        let pass = Array((passphrase ?? "").utf8)
        let encryption = encrypted ? "aes256-cbc" : "none"
        var priv = try privateBlob(key)
        if encrypted {
            let count = (16 - priv.count % 16) % 16
            priv += padding.map { Array($0.prefix(count)) } ?? KeyCipher.random(count)
        }
        var cipherKey: [UInt8] = [], iv: [UInt8] = [], macKey: [UInt8]
        if version == 2 {
            macKey = [UInt8](Insecure.SHA1.hash(data: Array("putty-private-key-file-mac-key".utf8) + pass))
            if encrypted {
                cipherKey = Array(([UInt8](Insecure.SHA1.hash(data: [0, 0, 0, 0] + pass))
                        + [UInt8](Insecure.SHA1.hash(data: [0, 0, 0, 1] + pass)))[0 ..< 32])
                iv = [UInt8](repeating: 0, count: 16)
            }
        } else if encrypted {
            let parameters = Argon2.Parameters(variant: argon2.variant, memoryKiB: argon2.memoryKiB, passes: argon2.passes,
                                               lanes: argon2.lanes, tagLength: 80)
            let derived = try Argon2.hash(password: pass, salt: argon2.salt, parameters: parameters)
            cipherKey = Array(derived[0 ..< 32])
            iv = Array(derived[32 ..< 48])
            macKey = Array(derived[48 ..< 80])
        } else {
            macKey = []
        }
        var macInput = SSHWireWriter()
        for field in [Array(key.algorithm.rawValue.utf8), Array(encryption.utf8), Array(key.comment.utf8), [UInt8](key.publicKeyBlob), priv] {
            macInput.string(field)
        }
        let mac: [UInt8] = version == 2
            ? [UInt8](HMAC<Insecure.SHA1>.authenticationCode(for: macInput.bytes, using: SymmetricKey(data: macKey)))
            : [UInt8](HMAC<SHA256>.authenticationCode(for: macInput.bytes, using: SymmetricKey(data: macKey)))
        let stored = encrypted ? try KeyCipher.cbc(.aes, decrypt: false, key: cipherKey, iv: iv, data: priv) : priv

        let publicLines = lines(Data(key.publicKeyBlob).base64EncodedString())
        let privateLines = lines(Data(stored).base64EncodedString())
        var text = "PuTTY-User-Key-File-\(version): \(key.algorithm.rawValue)\nEncryption: \(encryption)\nComment: \(key.comment)\n"
        text += "Public-Lines: \(publicLines.count)\n" + publicLines.map { $0 + "\n" }.joined()
        if version == 3, encrypted {
            text += "Key-Derivation: \(argon2.flavour)\nArgon2-Memory: \(argon2.memoryKiB)\nArgon2-Passes: \(argon2.passes)\n"
            text += "Argon2-Parallelism: \(argon2.lanes)\nArgon2-Salt: \(KeyTestSupport.hexString(argon2.salt))\n"
        }
        text += "Private-Lines: \(privateLines.count)\n" + privateLines.map { $0 + "\n" }.joined()
        return text + "Private-MAC: \(KeyTestSupport.hexString(mac))\n"
    }

    /// PuTTY private blob: RSA `mpint d, p, q, iqmp`; ECDSA `mpint d`; Ed25519 `string seed(32)`.
    static func privateBlob(_ key: SSHPrivateKey) throws -> [UInt8] {
        var fields = SSHWireReader(key.privateFields.bytes)
        var writer = SSHWireWriter()
        switch key.algorithm {
        case .rsa:
            let values = try (0 ..< 6).map { _ in try fields.mpint() } // n, e, d, iqmp, p, q
            for index in [2, 4, 5, 3] { writer.mpint(values[index]) }
        case .ecdsaP256, .ecdsaP384, .ecdsaP521:
            _ = try fields.string()
            _ = try fields.string()
            writer.mpint(try fields.mpint())
        case .ed25519:
            _ = try fields.string()
            writer.string(Array(try fields.string()[0 ..< 32]))
        }
        return writer.bytes
    }

    private static func lines(_ base64: String) -> [String] {
        stride(from: 0, to: base64.count, by: 64).map { offset in
            let start = base64.index(base64.startIndex, offsetBy: offset)
            let end = base64.index(start, offsetBy: 64, limitedBy: base64.endIndex) ?? base64.endIndex
            return String(base64[start ..< end])
        }
    }
}
