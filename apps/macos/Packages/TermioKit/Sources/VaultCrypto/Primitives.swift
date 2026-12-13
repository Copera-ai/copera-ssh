import CryptoKit
import Foundation

/// HKDF, hash and comparison conventions of docs/E2E.md §2–3.
enum Primitives {
    /// `UTF8("termio/v1/" + name)`.
    static func label(_ name: String) -> Data {
        Data((VaultCrypto.labelPrefix + name).utf8)
    }

    /// `HKDF-SHA256(ikm, info = L(name), salt)` → 32 bytes. Empty salt = zero-length string.
    static func hkdf(_ ikm: SymmetricKey, _ name: DerivationLabel, salt: Data = Data()) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: label(name.rawValue), outputByteCount: VaultCrypto.keySize)
    }

    static func hkdf(_ ikm: Data, _ name: DerivationLabel, salt: Data = Data()) -> SymmetricKey {
        hkdf(SymmetricKey(data: ikm), name, salt: salt)
    }

    /// `SHA-256(L(label) ‖ parts…)`.
    static func hash(_ label: HashLabel, _ parts: Data...) -> Data {
        var hasher = SHA256()
        hasher.update(data: Primitives.label(label.rawValue))
        for part in parts { hasher.update(data: part) }
        return Data(hasher.finalize())
    }

    static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    /// Constant-time equality (length is not secret).
    static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (left, right) in zip(lhs, rhs) { diff |= left ^ right }
        return diff == 0
    }

    @discardableResult
    static func expectLength(_ data: Data, _ length: Int, _ what: String) throws -> Data {
        guard data.count == length else {
            throw VaultCryptoError.invalidInput("\(what) must be \(length) bytes, got \(data.count)")
        }
        return data
    }

    static func symmetricKey(_ data: Data, _ what: String) throws -> SymmetricKey {
        try SymmetricKey(data: expectLength(data, VaultCrypto.keySize, what))
    }

    /// `u32be(n)` for a `keyVersion` in 1 … 2³¹−1.
    static func keyVersionBytes(_ keyVersion: Int) throws -> Data {
        guard VaultCrypto.keyVersionRange.contains(keyVersion) else {
            throw VaultCryptoError.invalidInput("keyVersion out of range")
        }
        return u32be(UInt32(keyVersion))
    }

    static func u32be(_ value: UInt32) -> Data {
        Data([UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)])
    }

    /// `u32be(digest[0..4]) mod 10⁶`, zero-padded, shown as `"482 913"` (SAS and security code).
    static func sixDigitCode(_ digest: Data) -> String {
        let value = digest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000
        let digits = String(value)
        let padded = String(repeating: "0", count: 6 - digits.count) + digits
        return "\(padded.prefix(3)) \(padded.suffix(3))"
    }
}

/// HKDF info names of §3.1. Protocol constants: never renamed.
enum DerivationLabel: String, Sendable, CaseIterable {
    case recoveryKEK = "recovery-kek"
    case wrap
    case ownerProof = "owner-proof"
    case item
    case deviceGrant = "device-grant"
    case vaultGrant = "vault-grant"
}

/// Hash domains of §3.3. Protocol constants: never renamed.
enum HashLabel: String, Sendable, CaseIterable {
    case recoveryCheck = "recovery-check"
    case pairCommit = "pair-commit"
    case sas
    case inviteCommit = "invite-commit"
    case memberCode = "member-code"
}

extension SymmetricKey {
    /// Raw key bytes. Only for sealing a key or for test vectors; never log them.
    var rawBytes: Data { withUnsafeBytes { Data($0) } }
}
