import CryptoKit
import Foundation

/// Parser for the unencrypted `openssh-key-v1` private key format (PROTOCOL.key).
///
/// File layout (after PEM base64 decode):
///   "openssh-key-v1\0" | string ciphername | string kdfname | string kdfoptions
///   | uint32 nkeys(=1) | string publickey | string private_section
/// private_section:
///   uint32 check1 | uint32 check2(=check1) | string keytype | <type fields>
///   | string comment | padding 1,2,3,...
/// The <type fields> are exactly what SSH2_AGENTC_ADD_IDENTITY expects after keytype.
enum KeyError: Error, CustomStringConvertible {
    case notPEM
    case badMagic
    case encrypted(cipher: String, kdf: String)
    case unsupportedKeyCount(UInt32)
    case checkMismatch
    case unsupportedType(String)
    case malformed(String)

    var description: String {
        switch self {
        case .notPEM: "not an OpenSSH PEM private key"
        case .badMagic: "missing openssh-key-v1 magic"
        case let .encrypted(cipher, kdf): "key is encrypted (cipher=\(cipher), kdf=\(kdf)); in-app decrypt not implemented"
        case let .unsupportedKeyCount(count): "unsupported key count \(count)"
        case .checkMismatch: "checkint mismatch"
        case let .unsupportedType(type): "unsupported key type \(type)"
        case let .malformed(why): "malformed key: \(why)"
        }
    }
}

enum KeyMaterial {
    /// pk: 32 bytes, sk: 64 bytes (seed || pk).
    case ed25519(pk: [UInt8], sk: [UInt8])
    /// mpint payloads, in openssh-key-v1 / agent order.
    case rsa(n: [UInt8], e: [UInt8], d: [UInt8], iqmp: [UInt8], p: [UInt8], q: [UInt8])
    /// curve: "nistp256", q: 65-byte uncompressed point, d: mpint payload.
    case ecdsa(curve: String, q: [UInt8], d: [UInt8])
}

struct OpenSSHPrivateKey {
    let type: String
    let material: KeyMaterial
    let comment: String

    private static let magic = Array("openssh-key-v1".utf8) + [0]

    init(pem: [UInt8]) throws {
        let text = String(decoding: pem, as: UTF8.self)
        let begin = "-----BEGIN OPENSSH PRIVATE KEY-----"
        let end = "-----END OPENSSH PRIVATE KEY-----"
        guard let start = text.range(of: begin), let stop = text.range(of: end), start.upperBound <= stop.lowerBound
        else { throw KeyError.notPEM }
        let body = text[start.upperBound ..< stop.lowerBound].filter { !$0.isWhitespace }
        guard let blob = Data(base64Encoded: String(body)) else { throw KeyError.notPEM }
        try self.init(blob: [UInt8](blob))
    }

    init(blob: [UInt8]) throws {
        guard blob.starts(with: Self.magic) else { throw KeyError.badMagic }
        var reader = SSHReader(Array(blob.dropFirst(Self.magic.count)))
        let cipher = try reader.text()
        let kdf = try reader.text()
        _ = try reader.string() // kdfoptions: string salt | uint32 rounds (bcrypt)
        guard cipher == "none", kdf == "none" else { throw KeyError.encrypted(cipher: cipher, kdf: kdf) }
        let count = try reader.u32()
        guard count == 1 else { throw KeyError.unsupportedKeyCount(count) }
        let publicBlob = try reader.string()
        var priv = SSHReader(try reader.string())

        guard try priv.u32() == priv.u32() else { throw KeyError.checkMismatch }
        let type = try priv.text()
        let material: KeyMaterial
        switch type {
        case "ssh-ed25519":
            let pk = try priv.string()
            let sk = try priv.string()
            guard pk.count == 32, sk.count == 64, Array(sk[32...]) == pk else { throw KeyError.malformed("ed25519 sizes") }
            let derived = try Curve25519.Signing.PrivateKey(rawRepresentation: sk[0 ..< 32]).publicKey.rawRepresentation
            guard [UInt8](derived) == pk else { throw KeyError.malformed("ed25519 seed does not match public key") }
            material = .ed25519(pk: pk, sk: sk)
        case "ssh-rsa":
            material = try .rsa(n: priv.string(), e: priv.string(), d: priv.string(),
                                iqmp: priv.string(), p: priv.string(), q: priv.string())
        case "ecdsa-sha2-nistp256":
            let curve = try priv.text()
            let q = try priv.string()
            let d = try priv.string()
            guard curve == "nistp256", q.count == 65 else { throw KeyError.malformed("ecdsa curve/point") }
            let scalar = Array(d.drop { $0 == 0 }) // mpint may carry a leading 0x00
            guard scalar.count <= 32 else { throw KeyError.malformed("ecdsa scalar size") }
            let raw = [UInt8](repeating: 0, count: 32 - scalar.count) + scalar
            let derived = try P256.Signing.PrivateKey(rawRepresentation: raw).publicKey.x963Representation
            guard [UInt8](derived) == q else { throw KeyError.malformed("ecdsa scalar does not match point") }
            material = .ecdsa(curve: curve, q: q, d: d)
        default:
            throw KeyError.unsupportedType(type)
        }
        let comment = try priv.text()
        for (index, byte) in priv.rest().enumerated() where byte != UInt8(truncatingIfNeeded: index + 1) {
            throw KeyError.malformed("bad padding")
        }
        self.type = type
        self.material = material
        self.comment = comment
        guard self.publicBlob == publicBlob else { throw KeyError.malformed("public section mismatch") }
    }

    /// Public key blob (what `ssh-keygen -l` fingerprints and the agent lists).
    var publicBlob: [UInt8] {
        var writer = SSHWriter()
        writer.string(type)
        switch material {
        case let .ed25519(pk, _): writer.string(pk)
        case let .rsa(n, e, _, _, _, _): writer.string(e); writer.string(n)
        case let .ecdsa(curve, q, _): writer.string(curve); writer.string(q)
        }
        return writer.bytes
    }

    var fingerprint: String {
        let digest = Data(SHA256.hash(data: publicBlob)).base64EncodedString()
        return "SHA256:" + digest.replacingOccurrences(of: "=", with: "")
    }

    /// Appends `string keytype | <type fields> | string comment` (agent ADD_IDENTITY body).
    func writeAgentIdentity(into writer: inout SSHWriter) {
        writer.string(type)
        switch material {
        case let .ed25519(pk, sk):
            writer.string(pk); writer.string(sk)
        case let .rsa(n, e, d, iqmp, p, q):
            for field in [n, e, d, iqmp, p, q] { writer.string(field) }
        case let .ecdsa(curve, q, d):
            writer.string(curve); writer.string(q); writer.string(d)
        }
        writer.string(comment)
    }
}
