import CryptoKit
import Foundation

/// `seal(key, label, context, plaintext) = 0x01 ‖ nonce(12) ‖ ciphertext ‖ tag(16)`,
/// AES-256-GCM with `AAD = L(label) ‖ context` (docs/E2E.md §2, §3.2).
public enum Seal {
    public static let format: UInt8 = 0x01
    /// Bytes added to every plaintext (29).
    public static let overhead = 1 + VaultCrypto.gcmNonceSize + VaultCrypto.tagSize

    /// Every sealed value names its purpose; the label is bound into the AAD.
    /// Raw values are protocol constants: never renamed.
    public enum Label: String, Sendable, CaseIterable {
        case mkRecovery = "mk-recovery"
        case deviceGrant = "device-grant"
        case identityPrivate = "identity-private"
        case vaultGrant = "vault-grant"
        case pin
        /// Trust-on-first-use pin (§7.6): same blob as `pin`, different label, so a server
        /// cannot present an unverified pin as a verified one.
        case pinTofu = "pin-tofu"
        case item
    }

    /// Seals with a fresh random nonce. There is deliberately no public way to pass a nonce.
    public static func seal(_ plaintext: Data, key: SymmetricKey, label: Label, context: Data) throws -> Data {
        try seal(plaintext, key: key, label: label, context: context, nonce: AES.GCM.Nonce())
    }

    /// Deterministic variant for test vectors only. Never reuse a nonce with a key.
    static func seal(_ plaintext: Data, key: SymmetricKey, label: Label, context: Data, nonce: AES.GCM.Nonce) throws -> Data {
        guard key.bitCount == 256 else { throw VaultCryptoError.invalidInput("seal key must be 32 bytes") }
        let box = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: aad(label, context))
        var out = Data([format])
        out.append(contentsOf: nonce)
        out.append(box.ciphertext)
        out.append(box.tag)
        return out
    }

    /// Throws `invalidInput` (shorter than 29 B), `unsupportedFormat` or `authentication`.
    public static func open(_ sealed: Data, key: SymmetricKey, label: Label, context: Data) throws -> Data {
        guard sealed.count >= overhead else { throw VaultCryptoError.invalidInput("sealed blob too short") }
        let start = sealed.startIndex
        guard sealed[start] == format else { throw VaultCryptoError.unsupportedFormat }
        guard key.bitCount == 256 else { throw VaultCryptoError.invalidInput("seal key must be 32 bytes") }
        let nonceEnd = start + 1 + VaultCrypto.gcmNonceSize
        let tagStart = sealed.endIndex - VaultCrypto.tagSize
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: sealed[(start + 1)..<nonceEnd]),
                ciphertext: sealed[nonceEnd..<tagStart],
                tag: sealed[tagStart...]
            )
            return try AES.GCM.open(box, using: key, authenticating: aad(label, context))
        } catch {
            throw VaultCryptoError.authentication
        }
    }

    static func aad(_ label: Label, _ context: Data) -> Data {
        Primitives.label(label.rawValue) + context
    }
}
