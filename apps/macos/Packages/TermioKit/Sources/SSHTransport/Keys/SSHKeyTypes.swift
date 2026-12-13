import Foundation

/// SSH public key algorithms the app can parse, generate and load into the agent.
/// Raw values are the OpenSSH algorithm names stored in the vault `key` item (`docs/E2E.md` §8.2).
public enum SSHKeyAlgorithm: String, Sendable, CaseIterable, Hashable {
    case ed25519 = "ssh-ed25519"
    case ecdsaP256 = "ecdsa-sha2-nistp256"
    case ecdsaP384 = "ecdsa-sha2-nistp384"
    case ecdsaP521 = "ecdsa-sha2-nistp521"
    case rsa = "ssh-rsa"

    /// SSH curve identifier (`nistp256`…) for ECDSA, nil otherwise.
    public var curveName: String? {
        switch self {
        case .ecdsaP256: "nistp256"
        case .ecdsaP384: "nistp384"
        case .ecdsaP521: "nistp521"
        case .ed25519, .rsa: nil
        }
    }

    /// Big-endian private scalar length for ECDSA (`d` left-padded to this size).
    var scalarSize: Int {
        switch self {
        case .ecdsaP256: 32
        case .ecdsaP384: 48
        case .ecdsaP521: 66
        case .ed25519: 32
        case .rsa: 0
        }
    }

    static func ecdsa(curveName: String) -> SSHKeyAlgorithm? {
        allCases.first { $0.curveName == curveName }
    }
}

/// The container a private key was imported from.
public enum PrivateKeyFormat: String, Sendable, Hashable {
    /// `-----BEGIN OPENSSH PRIVATE KEY-----` (openssh-key-v1).
    case openSSH
    /// `RSA PRIVATE KEY` (PKCS#1), possibly with legacy `Proc-Type: 4,ENCRYPTED`.
    case pkcs1
    /// `EC PRIVATE KEY` (SEC1), possibly with legacy `Proc-Type: 4,ENCRYPTED`.
    case sec1
    /// `PRIVATE KEY` / `ENCRYPTED PRIVATE KEY` (PKCS#8, PEM or DER).
    case pkcs8
    /// `PuTTY-User-Key-File-2`.
    case ppk2
    /// `PuTTY-User-Key-File-3`.
    case ppk3
}

/// Key types offered by the Generate tab (`docs/plan.md` §8).
public enum SSHKeyGenerationType: String, Sendable, CaseIterable, Hashable {
    case ed25519
    case ecdsaP256
    case ecdsaP384
    case ecdsaP521
    case rsa2048
    case rsa4096

    public var algorithm: SSHKeyAlgorithm {
        switch self {
        case .ed25519: .ed25519
        case .ecdsaP256: .ecdsaP256
        case .ecdsaP384: .ecdsaP384
        case .ecdsaP521: .ecdsaP521
        case .rsa2048, .rsa4096: .rsa
        }
    }
}

/// Every failure of the key layer. Messages never contain key material or passphrases.
public enum SSHKeyError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Not a recognised private key, or structurally broken (truncated, bad base64, bad DER…).
    case invalidFormat(String)
    /// A key algorithm the app does not support (e.g. `ssh-dss`, `sk-ssh-ed25519@openssh.com`).
    case unsupportedAlgorithm(String)
    /// A cipher or KDF the app does not support.
    case unsupportedCipher(String)
    /// Encrypted PuTTY v3 key whose KDF parameters are outside what the app accepts.
    case unsupportedPPKv3Encryption
    /// The key is encrypted and no passphrase was given.
    case passphraseRequired
    /// Decryption failed: the passphrase is wrong (or the file is corrupt).
    case wrongPassphrase
    /// An unencrypted file whose integrity check (PPK MAC) does not match: the file was modified.
    case integrityCheckFailed
    /// The decoded key is inconsistent (public part does not match private part, bad sizes…).
    case invalidKey(String)
    /// Key generation or export failed in the platform crypto layer.
    case cryptoFailure(String)

    public var description: String {
        switch self {
        case let .invalidFormat(why): "Not a valid private key: \(why)"
        case let .unsupportedAlgorithm(name): "Unsupported key type \(name)"
        case let .unsupportedCipher(name): "Unsupported key encryption \(name)"
        case .unsupportedPPKv3Encryption:
            "Unsupported PuTTY key encryption. Convert it with `puttygen key.ppk -O private-openssh` or remove its passphrase"
        case .passphraseRequired: "This key is protected by a passphrase"
        case .wrongPassphrase: "Wrong passphrase"
        case .integrityCheckFailed: "The key file is corrupt or was modified (integrity check failed)"
        case let .invalidKey(why): "Invalid key: \(why)"
        case let .cryptoFailure(why): "Key operation failed: \(why)"
        }
    }
}
