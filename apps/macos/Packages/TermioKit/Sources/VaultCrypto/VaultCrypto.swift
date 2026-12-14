import Foundation

/// End-to-end encryption of docs/E2E.md (spec v1). Every value in this namespace is a
/// **protocol constant**, not branding: renaming the product never changes them.
public enum VaultCrypto {
    /// Domain-separation prefix of every HKDF info, AAD and hash input (`L(name)`, §2).
    /// Protocol constant: never changes with branding.
    public static let labelPrefix = "termio/v1/"

    /// Bundle id the keychain service is derived from. Protocol constant, frozen from the first
    /// Copera SSH release: never changes with branding (renaming the app must not orphan
    /// existing keychain items).
    public static let bundleIdentifier = "ai.copera.ssh"

    /// Keychain service of the MK and device key items. Protocol constant.
    public static let keychainService = bundleIdentifier + ".keys"

    /// Symmetric key size (MK, VK, derived keys).
    public static let keySize = 32
    /// AES-GCM nonce size.
    public static let gcmNonceSize = 12
    /// AES-GCM tag size.
    public static let tagSize = 16
    /// Pairing and invitation nonces (`nD`, `nO`, `nI`).
    public static let protocolNonceSize = 32
    /// Uncompressed SEC1 P-256 public key.
    public static let publicKeySize = 65
    /// Valid `keyVersion` range (§2).
    public static let keyVersionRange: ClosedRange<Int> = 1...Int(Int32.max)
}

/// Failures of the crypto core. `code` is the shared error code of docs/E2E.md §2 and the vectors.
public enum VaultCryptoError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Wrong length, bad encoding or malformed value. The message never contains key material.
    case invalidInput(String)
    /// Sealed blob with a format byte other than `0x01`.
    case unsupportedFormat
    /// AES-GCM tag check failed: wrong key, label or context, or tampered data.
    case authentication
    /// Recovery key typo detected by its checksum.
    case checksum
    /// Pairing or invitation nonce does not match the commitment.
    case commitment
    /// Item padding is malformed.
    case padding
    /// A vault grant from someone other than a verified granter (no pin, or it does not open).
    case untrustedGranter
    /// A grant or item older than what this device has already seen.
    case staleKeyVersion

    public var code: String {
        switch self {
        case .invalidInput: "invalid-input"
        case .unsupportedFormat: "unsupported-format"
        case .authentication: "authentication"
        case .checksum: "checksum"
        case .commitment: "commitment"
        case .padding: "padding"
        case .untrustedGranter: "untrusted-granter"
        case .staleKeyVersion: "stale-key-version"
        }
    }

    public var description: String {
        if case let .invalidInput(message) = self { return "\(code): \(message)" }
        return code
    }
}
