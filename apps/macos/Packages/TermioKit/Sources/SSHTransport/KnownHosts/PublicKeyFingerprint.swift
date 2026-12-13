import Foundation

/// Fingerprints of an SSH public key blob, formatted like `ssh-keygen -l` (public face of the
/// Keys module's `SSHFingerprint`).
public enum PublicKeyFingerprint {
    /// `SHA256:<base64, no padding>`.
    public static func sha256(of publicKeyBlob: Data) -> String { SSHFingerprint.sha256(publicKeyBlob) }
    /// `MD5:aa:bb:…` (legacy display).
    public static func md5(of publicKeyBlob: Data) -> String { SSHFingerprint.md5(publicKeyBlob) }
    /// From the base64 key field of a `known_hosts`/`authorized_keys` line; nil if not base64.
    public static func sha256(base64 key: String) -> String? { Data(base64Encoded: key).map(sha256(of:)) }
}
