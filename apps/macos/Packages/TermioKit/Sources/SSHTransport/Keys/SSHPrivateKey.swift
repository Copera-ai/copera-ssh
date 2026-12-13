import CryptoKit
import Foundation

/// A decrypted, validated private key, ready to be stored as OpenSSH text or loaded into the agent.
///
/// The secret part is kept only as the OpenSSH/agent field encoding (the bytes that follow the key
/// type in an `openssh-key-v1` private section and in `SSH2_AGENTC_ADD_IDENTITY`), inside `SecretBytes`.
public struct SSHPrivateKey: Sendable, Equatable {
    public let algorithm: SSHKeyAlgorithm
    /// SSH public key blob (`string type ‖ type fields`), what the agent lists and fingerprints hash.
    public let publicKeyBlob: Data
    public var comment: String
    /// Type-specific private fields in OpenSSH order (see type doc). Secret.
    let privateFields: SecretBytes

    init(components: KeyComponents, comment: String) throws {
        var pub = SSHWireWriter()
        var fields = SSHWireWriter()
        switch components {
        case let .ed25519(seed, expectedPublic):
            guard seed.count == 32 else { throw SSHKeyError.invalidKey("ed25519 seed must be 32 bytes") }
            let derived = try Self.ed25519Public(seed: seed)
            if let expectedPublic, expectedPublic != derived {
                throw SSHKeyError.invalidKey("ed25519 private key does not match its public key")
            }
            pub.string(SSHKeyAlgorithm.ed25519.rawValue)
            pub.string(derived)
            fields.string(derived)
            fields.string(seed + derived)
            algorithm = .ed25519
        case let .ecdsa(curve, scalar, expectedPoint):
            guard let curveName = curve.curveName else { throw SSHKeyError.invalidKey("not an ECDSA algorithm") }
            var raw = try fixedWidth(scalar, size: curve.scalarSize)
            defer { raw.wipe() }
            let point = try Self.ecdsaPublic(curve: curve, scalar: raw)
            if let expectedPoint, expectedPoint != point {
                throw SSHKeyError.invalidKey("ECDSA private key does not match its public point")
            }
            pub.string(curve.rawValue)
            pub.string(curveName)
            pub.string(point)
            fields.string(curveName)
            fields.string(point)
            fields.mpint(raw)
            algorithm = curve
        case let .rsa(rsa):
            try rsa.validate()
            pub.string(SSHKeyAlgorithm.rsa.rawValue)
            pub.mpint(rsa.e)
            pub.mpint(rsa.n)
            for value in [rsa.n, rsa.e, rsa.d, rsa.iqmp, rsa.p, rsa.q] { fields.mpint(value) }
            algorithm = .rsa
        }
        publicKeyBlob = Data(pub.bytes)
        var secret = fields.take()
        privateFields = SecretBytes(consuming: &secret)
        self.comment = comment
    }

    // MARK: - Public representations

    /// `authorized_keys` line: `type base64(blob)[ comment]`.
    public var authorizedKeysLine: String {
        let line = "\(algorithm.rawValue) \(publicKeyBlob.base64EncodedString())"
        return comment.isEmpty ? line : "\(line) \(comment)"
    }

    /// `SHA256:<base64 without padding>`, as printed by `ssh-keygen -l`.
    public var fingerprintSHA256: String { SSHFingerprint.sha256(publicKeyBlob) }

    /// `MD5:aa:bb:…`, as printed by `ssh-keygen -l -E md5` (legacy display only).
    public var fingerprintMD5: String { SSHFingerprint.md5(publicKeyBlob) }

    // MARK: - Generation

    /// Generates a new key with the platform CSPRNG (CryptoKit / Security).
    public static func generate(_ type: SSHKeyGenerationType, comment: String = "") throws(SSHKeyError) -> SSHPrivateKey {
        do {
            switch type {
            case .ed25519:
                var seed = [UInt8](Curve25519.Signing.PrivateKey().rawRepresentation)
                defer { seed.wipe() }
                return try SSHPrivateKey(components: .ed25519(seed: seed, publicKey: nil), comment: comment)
            case .ecdsaP256, .ecdsaP384, .ecdsaP521:
                var scalar: [UInt8] = switch type {
                case .ecdsaP256: [UInt8](P256.Signing.PrivateKey().rawRepresentation)
                case .ecdsaP384: [UInt8](P384.Signing.PrivateKey().rawRepresentation)
                default: [UInt8](P521.Signing.PrivateKey().rawRepresentation)
                }
                defer { scalar.wipe() }
                return try SSHPrivateKey(components: .ecdsa(type.algorithm, d: scalar, publicPoint: nil), comment: comment)
            case .rsa2048, .rsa4096:
                let rsa = try RSAComponents.generate(bits: type == .rsa2048 ? 2048 : 4096)
                return try SSHPrivateKey(components: .rsa(rsa), comment: comment)
            }
        } catch {
            throw SSHKeyError.wrap(error)
        }
    }

    // MARK: - Private-field decoding (openssh-key-v1 private section / agent order)

    /// Reads `string keytype ‖ <type fields>` and validates the key.
    static func read(from reader: inout SSHWireReader, comment: (inout SSHWireReader) throws -> String) throws -> SSHPrivateKey {
        let type = try reader.text()
        guard let algorithm = SSHKeyAlgorithm(rawValue: type) else { throw SSHKeyError.unsupportedAlgorithm(type) }
        let components: KeyComponents
        switch algorithm {
        case .ed25519:
            let pk = try reader.string()
            var sk = try reader.string()
            defer { sk.wipe() }
            guard pk.count == 32, sk.count == 64, Array(sk[32...]) == pk else { throw SSHKeyError.invalidKey("ed25519 field sizes") }
            components = .ed25519(seed: Array(sk[0 ..< 32]), publicKey: pk)
        case .ecdsaP256, .ecdsaP384, .ecdsaP521:
            let curve = try reader.text()
            guard curve == algorithm.curveName else { throw SSHKeyError.invalidKey("ECDSA curve name mismatch") }
            let point = try reader.string()
            components = try .ecdsa(algorithm, d: reader.mpint(), publicPoint: point)
        case .rsa:
            components = try .rsa(RSAComponents(n: reader.mpint(), e: reader.mpint(), d: reader.mpint(),
                                                 iqmp: reader.mpint(), p: reader.mpint(), q: reader.mpint()))
        }
        return try SSHPrivateKey(components: components, comment: comment(&reader))
    }

    // MARK: - Helpers

    static func ed25519Public(seed: [UInt8]) throws -> [UInt8] {
        [UInt8](try Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation)
    }

    static func ecdsaPublic(curve: SSHKeyAlgorithm, scalar: [UInt8]) throws -> [UInt8] {
        do {
            switch curve {
            case .ecdsaP256: return [UInt8](try P256.Signing.PrivateKey(rawRepresentation: scalar).publicKey.x963Representation)
            case .ecdsaP384: return [UInt8](try P384.Signing.PrivateKey(rawRepresentation: scalar).publicKey.x963Representation)
            case .ecdsaP521: return [UInt8](try P521.Signing.PrivateKey(rawRepresentation: scalar).publicKey.x963Representation)
            case .ed25519, .rsa: throw SSHKeyError.invalidKey("not an ECDSA algorithm")
            }
        } catch let error as SSHKeyError {
            throw error
        } catch {
            throw SSHKeyError.invalidKey("ECDSA private scalar out of range")
        }
    }
}

/// Algorithm-specific key material as decoded from any import format (magnitudes are big-endian).
enum KeyComponents {
    /// 32-byte seed; the public key is derived and compared when given.
    case ed25519(seed: [UInt8], publicKey: [UInt8]?)
    /// Private scalar `d`; the public point (uncompressed SEC1) is derived and compared when given.
    case ecdsa(SSHKeyAlgorithm, d: [UInt8], publicPoint: [UInt8]?)
    case rsa(RSAComponents)
}

enum SSHFingerprint {
    static func sha256(_ blob: Data) -> String {
        "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    static func md5(_ blob: Data) -> String {
        "MD5:" + Insecure.MD5.hash(data: blob).map { String(format: "%02x", $0) }.joined(separator: ":")
    }
}

extension SSHKeyError {
    /// Maps any error thrown inside the key layer to `SSHKeyError` (platform errors become `cryptoFailure`).
    static func wrap(_ error: any Error) -> SSHKeyError {
        if let error = error as? SSHKeyError { return error }
        return .cryptoFailure(String(describing: type(of: error)))
    }
}
