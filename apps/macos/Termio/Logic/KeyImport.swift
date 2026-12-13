import Foundation
import SSHTransport
import TermioCore

/// The key-save pipeline behind Paste, Import and Generate, and the passphrase edits of the key
/// details panel. Whatever the source format, the vault stores OpenSSH text (`docs/E2E.md` §8.2):
/// `keyType` = OpenSSH algorithm name, `privateKey` = OpenSSH private key (encrypted with the key's
/// passphrase when it has one), `publicKey` = authorized_keys line.
///
/// Decryption and bcrypt re-encryption are slow: call these off the main actor.
enum KeyImport {
    /// The vault fields derived from one private key.
    struct Material: Sendable, Equatable {
        var keyType: String
        var privateKey: String
        var publicKey: String
        var fingerprint: String
    }

    /// What the Generate tab offers.
    enum GeneratedKind: String, CaseIterable, Sendable {
        case ed25519
        case ecdsa
        case rsa
    }

    /// Files bigger than this are not private keys.
    static let maximumFileSize = 256 * 1024

    // MARK: Paste / Import

    static func parse(text: String) throws(SSHKeyError) -> ParsedPrivateKey {
        try ParsedPrivateKey.parse(text)
    }

    static func parse(data: Data) throws(SSHKeyError) -> ParsedPrivateKey {
        guard data.count <= maximumFileSize else { throw SSHKeyError.invalidFormat("the file is too large to be a key") }
        return try ParsedPrivateKey.parse(data: data)
    }

    /// Decrypts `parsed` and converts it. An encrypted key stays encrypted with the same passphrase.
    static func material(from parsed: ParsedPrivateKey, passphrase: String?) throws(SSHKeyError) -> Material {
        let key = try parsed.decrypt(passphrase: passphrase)
        return try material(from: key, passphrase: parsed.isEncrypted ? passphrase : nil)
    }

    /// OpenSSH text (encrypted when `passphrase` is non-empty), public line and fingerprint.
    static func material(from key: SSHPrivateKey, passphrase: String?) throws(SSHKeyError) -> Material {
        let text = try key.openSSHText(passphrase: nonEmpty(passphrase))
        return Material(
            keyType: key.algorithm.rawValue, privateKey: text,
            publicKey: key.authorizedKeysLine, fingerprint: key.fingerprintSHA256
        )
    }

    // MARK: Generate

    static func generationType(_ kind: GeneratedKind, bits: Int) -> SSHKeyGenerationType {
        switch (kind, bits) {
        case (.ed25519, _): .ed25519
        case (.ecdsa, 384): .ecdsaP384
        case (.ecdsa, 521): .ecdsaP521
        case (.ecdsa, _): .ecdsaP256
        case (.rsa, 2048): .rsa2048
        case (.rsa, _): .rsa4096
        }
    }

    /// Sizes offered per kind (first = default).
    static func sizes(for kind: GeneratedKind) -> [Int] {
        switch kind {
        case .ed25519: []
        case .ecdsa: [256, 384, 521]
        case .rsa: [4096, 2048]
        }
    }

    static func generate(_ type: SSHKeyGenerationType, comment: String, passphrase: String?) throws(SSHKeyError) -> Material {
        let key = try SSHPrivateKey.generate(type, comment: comment)
        return try material(from: key, passphrase: passphrase)
    }

    // MARK: Vault item

    /// The `KeyItem` to save. The passphrase is kept only when the user asked to save it.
    static func item(_ material: Material, label: String, vault: VaultID, passphrase: String?, savePassphrase: Bool) -> KeyItem {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return KeyItem(
            vaultID: vault, label: trimmed.isEmpty ? "Key" : trimmed, keyType: material.keyType,
            privateKey: material.privateKey, publicKey: material.publicKey,
            passphrase: savePassphrase ? nonEmpty(passphrase) : nil
        )
    }

    /// A label from an imported file name: `id_ed25519`, `deploy.pem` → `deploy`.
    static func label(fromFileName name: String) -> String {
        let known: Set<String> = ["pem", "key", "ppk", "der", "openssh", "priv", "txt"]
        let url = URL(fileURLWithPath: name)
        let base = known.contains(url.pathExtension.lowercased()) ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
        return base.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Stored key

    /// Whether the stored OpenSSH text is encrypted; nil when it is missing or unreadable.
    static func isEncrypted(_ item: KeyItem) -> Bool? {
        guard !item.privateKey.isEmpty, let parsed = try? ParsedPrivateKey.parse(item.privateKey) else { return nil }
        return parsed.isEncrypted
    }

    /// Checks a passphrase against the stored key (decrypts it).
    static func verify(_ item: KeyItem, passphrase: String?) throws(SSHKeyError) {
        _ = try ParsedPrivateKey.parse(item.privateKey).decrypt(passphrase: passphrase)
    }

    /// Re-encrypts the stored key with `new` (nil or empty removes the passphrase). `current` is
    /// needed when the key is encrypted. The saved passphrase follows the change when `save` is on.
    static func changePassphrase(of item: KeyItem, current: String?, new: String?, save: Bool) throws(SSHKeyError) -> KeyItem {
        let key = try ParsedPrivateKey.parse(item.privateKey).decrypt(passphrase: current)
        var copy = item
        let material = try material(from: key, passphrase: new)
        copy.privateKey = material.privateKey
        copy.publicKey = material.publicKey
        copy.keyType = material.keyType
        copy.passphrase = save ? nonEmpty(new) : nil
        return copy
    }

    /// `SHA256:…` of an authorized_keys line (`type base64 [comment]`).
    static func fingerprint(ofPublicKey line: String) -> String? {
        let fields = line.split(whereSeparator: \.isWhitespace)
        guard fields.count >= 2 else { return nil }
        return PublicKeyFingerprint.sha256(base64: String(fields[1]))
    }

    /// File name for Export public key: the label made safe, with `.pub`.
    static func publicKeyFileName(label: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let cleaned = String(label.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
            .trimmingCharacters(in: CharacterSet(charactersIn: "._"))
        return (cleaned.isEmpty ? "key" : cleaned) + ".pub"
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
