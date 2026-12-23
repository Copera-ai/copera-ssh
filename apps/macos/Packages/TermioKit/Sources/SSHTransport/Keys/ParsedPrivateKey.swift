import Foundation

/// A private key read from pasted text or an imported file, before (optional) decryption.
///
/// Formats are auto-detected: OpenSSH, PEM (PKCS#1, SEC1, PKCS#8, legacy encrypted), PuTTY PPK v2/v3,
/// and binary DER (PKCS#8, PKCS#1, SEC1). Unencrypted keys are fully decoded and validated here, so
/// `decrypt(passphrase:)` cannot fail for them.
public struct ParsedPrivateKey: Sendable {
    public let format: PrivateKeyFormat
    /// Nil only when the container hides it until decryption (encrypted PKCS#8, encrypted SEC1).
    public let algorithm: SSHKeyAlgorithm?
    /// Nil when the container has no cleartext public key (encrypted PEM / PKCS#8).
    public let publicKeyBlob: Data?
    /// The file's comment (OpenSSH, PuTTY); empty for PEM.
    public let comment: String
    public let isEncrypted: Bool

    private let payload: Payload

    private enum Payload: Sendable {
        case decoded(SSHPrivateKey)
        case openSSH(OpenSSHKeyFormat.Container)
        case legacyPEM(PEMKeyFormat.LegacyEncrypted)
        case encryptedPKCS8([UInt8])
        case ppk(PPKKeyFormat.File)
    }

    /// `SHA256:…` of the public key when it is known before decryption.
    public var fingerprintSHA256: String? { publicKeyBlob.map(SSHFingerprint.sha256) }

    // MARK: - Parsing

    public static func parse(_ text: String) throws(SSHKeyError) -> ParsedPrivateKey {
        do {
            return try parseText(text)
        } catch {
            throw SSHKeyError.wrap(error)
        }
    }

    /// Imported file contents: text formats, or binary DER / openssh-key-v1.
    public static func parse(data: Data) throws(SSHKeyError) -> ParsedPrivateKey {
        do {
            if let text = text(of: data), text.contains("-----BEGIN ") || PPKKeyFormat.isPPK(text) {
                return try parseText(text)
            }
            return try parseBinary([UInt8](data))
        } catch {
            throw SSHKeyError.wrap(error)
        }
    }

    /// Returns the usable key. `passphrase` is ignored for unencrypted keys.
    public func decrypt(passphrase: String?) throws(SSHKeyError) -> SSHPrivateKey {
        do {
            switch payload {
            case let .decoded(key): return key
            case let .openSSH(container): return try OpenSSHKeyFormat.decrypt(container, passphrase: passphrase)
            case let .legacyPEM(legacy): return try PEMKeyFormat.decrypt(legacy, passphrase: passphrase)
            case let .encryptedPKCS8(der): return try PEMKeyFormat.decryptPKCS8(der, passphrase: passphrase)
            case let .ppk(file): return try PPKKeyFormat.decrypt(file, passphrase: passphrase)
            }
        } catch {
            throw SSHKeyError.wrap(error)
        }
    }

    // MARK: - Detection

    /// The file as text, by its byte order mark, else as UTF-8. nil when it is not text.
    private static func text(of file: Data) -> String? {
        let marks: [([UInt8], String.Encoding)] = [
            ([0xEF, 0xBB, 0xBF], .utf8), ([0xFF, 0xFE], .utf16LittleEndian), ([0xFE, 0xFF], .utf16BigEndian),
        ]
        for (mark, encoding) in marks where file.starts(with: mark) {
            return String(data: Data(file.dropFirst(mark.count)), encoding: encoding)
        }
        return String(data: file, encoding: .utf8)
    }

    private static func parseText(_ text: String) throws -> ParsedPrivateKey {
        if PPKKeyFormat.isPPK(text) { return try ppk(PPKKeyFormat.parse(text)) }
        let blocks = try PEMArmor.blocks(text)
        guard let armor = blocks.first(where: { $0.label != "EC PARAMETERS" }) else {
            if looksLikePublicKey(text) { throw SSHKeyError.invalidFormat("this is a public key; the private key is needed") }
            throw SSHKeyError.invalidFormat("no private key found")
        }
        let encrypted = armor.headers["Proc-Type"]?.uppercased().contains("ENCRYPTED") ?? false
        switch armor.label {
        case OpenSSHKeyFormat.label:
            return try openSSH(armor.body)
        case "RSA PRIVATE KEY":
            return try pem(.pkcs1, format: .pkcs1, encrypted: encrypted, armor: armor, algorithm: .rsa)
        case "EC PRIVATE KEY":
            return try pem(.sec1, format: .sec1, encrypted: encrypted, armor: armor, algorithm: nil)
        case "PRIVATE KEY":
            return decoded(try PEMKeyFormat.pkcs8(armor.body), format: .pkcs8)
        case "ENCRYPTED PRIVATE KEY":
            return ParsedPrivateKey(format: .pkcs8, algorithm: nil, publicKeyBlob: nil, comment: "", isEncrypted: true,
                                    payload: .encryptedPKCS8(armor.body))
        case "DSA PRIVATE KEY":
            throw SSHKeyError.unsupportedAlgorithm("ssh-dss")
        case "PUBLIC KEY", "RSA PUBLIC KEY", "SSH2 PUBLIC KEY":
            throw SSHKeyError.invalidFormat("this is a public key; the private key is needed")
        default:
            throw SSHKeyError.invalidFormat("unsupported block \(armor.label)")
        }
    }

    private static func parseBinary(_ bytes: [UInt8]) throws -> ParsedPrivateKey {
        if bytes.starts(with: OpenSSHKeyFormat.magic) { return try openSSH(bytes) }
        guard bytes.first == DERReader.Tag.sequence else { throw SSHKeyError.invalidFormat("no private key found") }
        if let key = try? PEMKeyFormat.pkcs8(bytes) { return decoded(key, format: .pkcs8) }
        if let key = try? PEMKeyFormat.decode(.pkcs1, der: bytes) { return decoded(key, format: .pkcs1) }
        if let key = try? PEMKeyFormat.decode(.sec1, der: bytes) { return decoded(key, format: .sec1) }
        // EncryptedPrivateKeyInfo: validate its structure now (errors other than the passphrase surface here).
        do {
            _ = try PEMKeyFormat.decryptPKCS8(bytes, passphrase: nil)
        } catch SSHKeyError.passphraseRequired {
            return ParsedPrivateKey(format: .pkcs8, algorithm: nil, publicKeyBlob: nil, comment: "", isEncrypted: true,
                                    payload: .encryptedPKCS8(bytes))
        } catch let error as SSHKeyError {
            if case .unsupportedCipher = error { throw error }
        }
        throw SSHKeyError.invalidFormat("unrecognised DER private key")
    }

    private static func openSSH(_ blob: [UInt8]) throws -> ParsedPrivateKey {
        let container = try OpenSSHKeyFormat.parseContainer(blob)
        guard container.isEncrypted else {
            return decoded(try OpenSSHKeyFormat.decrypt(container, passphrase: nil), format: .openSSH)
        }
        var reader = SSHWireReader(container.publicBlob)
        let type = try reader.text()
        guard let algorithm = SSHKeyAlgorithm(rawValue: type) else { throw SSHKeyError.unsupportedAlgorithm(type) }
        return ParsedPrivateKey(format: .openSSH, algorithm: algorithm, publicKeyBlob: Data(container.publicBlob),
                                comment: "", isEncrypted: true, payload: .openSSH(container))
    }

    private static func pem(_ structure: PEMKeyFormat.Structure, format: PrivateKeyFormat, encrypted: Bool,
                            armor: PEMArmor, algorithm: SSHKeyAlgorithm?) throws -> ParsedPrivateKey {
        guard encrypted else { return decoded(try PEMKeyFormat.decode(structure, der: armor.body), format: format) }
        let legacy = try PEMKeyFormat.legacy(structure, headers: armor.headers, body: armor.body)
        return ParsedPrivateKey(format: format, algorithm: algorithm, publicKeyBlob: nil, comment: "",
                                isEncrypted: true, payload: .legacyPEM(legacy))
    }

    private static func ppk(_ file: PPKKeyFormat.File) throws -> ParsedPrivateKey {
        let format: PrivateKeyFormat = file.version == 2 ? .ppk2 : .ppk3
        guard file.isEncrypted else { return decoded(try PPKKeyFormat.decrypt(file, passphrase: nil), format: format) }
        guard let algorithm = SSHKeyAlgorithm(rawValue: file.algorithmName) else {
            throw SSHKeyError.unsupportedAlgorithm(file.algorithmName)
        }
        return ParsedPrivateKey(format: format, algorithm: algorithm, publicKeyBlob: Data(file.publicBlob),
                                comment: file.comment, isEncrypted: true, payload: .ppk(file))
    }

    private static func decoded(_ key: SSHPrivateKey, format: PrivateKeyFormat) -> ParsedPrivateKey {
        ParsedPrivateKey(format: format, algorithm: key.algorithm, publicKeyBlob: key.publicKeyBlob,
                         comment: key.comment, isEncrypted: false, payload: .decoded(key))
    }

    private static func looksLikePublicKey(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return SSHKeyAlgorithm.allCases.contains { trimmed.hasPrefix($0.rawValue + " ") } || trimmed.hasPrefix("---- BEGIN SSH2 PUBLIC KEY")
    }
}
