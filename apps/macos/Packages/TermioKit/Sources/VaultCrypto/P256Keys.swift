import CryptoKit
import Foundation

/// A P-256 key-agreement private key: software or Secure Enclave.
public protocol KeyAgreementPrivateKey: Sendable {
    var p256PublicKey: P256.KeyAgreement.PublicKey { get }
    func sharedSecretFromKeyAgreement(with publicKeyShare: P256.KeyAgreement.PublicKey) throws -> SharedSecret
}

extension P256.KeyAgreement.PrivateKey: KeyAgreementPrivateKey {
    public var p256PublicKey: P256.KeyAgreement.PublicKey { publicKey }
}

extension SecureEnclave.P256.KeyAgreement.PrivateKey: KeyAgreementPrivateKey {
    public var p256PublicKey: P256.KeyAgreement.PublicKey { publicKey }
}

/// P-256 encodings of §2: 65-byte uncompressed SEC1 public keys, 32-byte scalars.
public enum P256Codec {
    /// Parses `0x04 ‖ x ‖ y`; checks length, prefix and that the point is on the curve.
    public static func publicKey(_ data: Data) throws -> P256.KeyAgreement.PublicKey {
        guard data.count == VaultCrypto.publicKeySize, data.first == 0x04,
              let key = try? P256.KeyAgreement.PublicKey(x963Representation: data)
        else { throw VaultCryptoError.invalidInput("invalid P-256 public key") }
        return key
    }

    /// Validates and returns the canonical 65-byte encoding.
    public static func validatedPublicKey(_ data: Data) throws -> Data {
        try publicKey(data).x963Representation
    }

    /// A private key from its 32-byte big-endian scalar `d`.
    static func privateKey(scalar: Data) throws -> P256.KeyAgreement.PrivateKey {
        do {
            return try P256.KeyAgreement.PrivateKey(rawRepresentation: Primitives.expectLength(scalar, 32, "P-256 scalar"))
        } catch let error as VaultCryptoError {
            throw error
        } catch {
            throw VaultCryptoError.invalidInput("invalid P-256 scalar")
        }
    }

    /// ECDH x-coordinate (32 bytes). Only ever used as HKDF input.
    static func ecdh(_ privateKey: some KeyAgreementPrivateKey, _ publicKey: P256.KeyAgreement.PublicKey) throws -> Data {
        try privateKey.sharedSecretFromKeyAgreement(with: publicKey).withUnsafeBytes { Data($0) }
    }
}

/// A fresh ephemeral key `E` (§5.2, §6.2). Production code only obtains it through
/// ``generate()``; the scalar-based init is internal and used by test vectors only.
struct EphemeralKey: Sendable {
    let privateKey: P256.KeyAgreement.PrivateKey

    static func generate() -> EphemeralKey {
        EphemeralKey(privateKey: P256.KeyAgreement.PrivateKey())
    }

    var publicKeyData: Data { privateKey.publicKey.x963Representation }
}
