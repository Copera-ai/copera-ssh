import Foundation
import SSHTransport

/// User-facing text for every key failure. Never includes key material or passphrases.
enum KeyErrorText {
    static let puttygenHint = "puttygen key.ppk -O private-openssh -o key"

    static func message(for error: SSHKeyError) -> String {
        switch error {
        case let .invalidFormat(why):
            if why.contains("public key") {
                return "This is a public key. Paste the private key instead (the file without .pub)."
            }
            return "This does not look like a private key (\(why)). Supported: OpenSSH, PEM (PKCS#1, SEC1, PKCS#8) and PuTTY .ppk."
        case let .unsupportedAlgorithm(name):
            if name == "ssh-dss" { return "DSA keys are no longer supported. Use an ED25519, ECDSA or RSA key." }
            if name.hasPrefix("sk-") { return "Security-key (FIDO) keys are not supported yet." }
            return "Keys of type \(name) are not supported. Use an ED25519, ECDSA or RSA key."
        case let .unsupportedCipher(name):
            return "The key is encrypted with \(name), which is not supported. Re-encrypt it with ssh-keygen -p -f <file>."
        case .unsupportedPPKv3Encryption:
            return "This PuTTY key uses Argon2 settings that are too heavy to unlock here. Convert it with \(puttygenHint) and import the result."
        case .passphraseRequired:
            return "This key is protected by a passphrase. Enter it to continue."
        case .wrongPassphrase:
            return "Wrong passphrase. Try again."
        case .integrityCheckFailed:
            return "The key file is damaged or was edited by hand (integrity check failed)."
        case let .invalidKey(why):
            return "The key is damaged: \(why)."
        case let .cryptoFailure(why):
            return "The key could not be processed: \(why)."
        }
    }

    /// Message for any error thrown around key work.
    static func message(for error: any Error) -> String {
        if let error = error as? SSHKeyError { return message(for: error) }
        return "The key could not be read or saved."
    }

    /// One sample per error kind (debug automation and tests).
    static let samples: [String: SSHKeyError] = [
        "format": .invalidFormat("no private key found"),
        "public": .invalidFormat("this is a public key; the private key is needed"),
        "dsa": .unsupportedAlgorithm("ssh-dss"),
        "algorithm": .unsupportedAlgorithm("ssh-xmss@openssh.com"),
        "cipher": .unsupportedCipher("chacha20-poly1305@openssh.com"),
        "ppk3": .unsupportedPPKv3Encryption,
        "passphrase": .passphraseRequired,
        "wrong": .wrongPassphrase,
        "corrupt": .integrityCheckFailed,
        "invalid": .invalidKey("public key section does not match the private key"),
        "crypto": .cryptoFailure("key generation failed"),
    ]
}
