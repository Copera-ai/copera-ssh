import CommonCrypto
import CryptoKit
import Foundation

/// OpenSSL-style private keys: PKCS#1 (`RSA PRIVATE KEY`), SEC1 (`EC PRIVATE KEY`), PKCS#8 (`PRIVATE KEY`,
/// `ENCRYPTED PRIVATE KEY` with PBES2) and legacy RFC 1421 encryption (`Proc-Type: 4,ENCRYPTED`).
enum PEMKeyFormat {
    enum Structure: Sendable {
        case pkcs1
        case sec1
        case pkcs8
    }

    /// Legacy encrypted PEM body, kept until a passphrase is supplied.
    struct LegacyEncrypted: Sendable {
        let structure: Structure
        let cipherName: String
        let iv: [UInt8]
        let ciphertext: [UInt8]
    }

    // MARK: - Unencrypted DER

    static func decode(_ structure: Structure, der: [UInt8]) throws -> SSHPrivateKey {
        switch structure {
        case .pkcs1:
            return try SSHPrivateKey(components: .rsa(RSAComponents(pkcs1: der)), comment: "")
        case .sec1:
            return try SSHPrivateKey(components: sec1(der, curve: nil), comment: "")
        case .pkcs8:
            return try pkcs8(der)
        }
    }

    /// `ECPrivateKey ::= SEQUENCE { version 1, privateKey OCTET STRING, [0] parameters, [1] publicKey }`.
    static func sec1(_ der: [UInt8], curve outerCurve: SSHKeyAlgorithm?) throws -> KeyComponents {
        var outer = DERReader(der)
        var seq = try outer.sequence()
        guard try seq.smallInteger() == 1 else { throw SSHKeyError.invalidFormat("unsupported ECPrivateKey version") }
        let scalar = try seq.octetString()
        var curve = outerCurve
        if var params = try seq.optionalExplicit(0) { curve = try ecCurve(&params) }
        var point: [UInt8]?
        if var publicKey = try seq.optionalExplicit(1) { point = try publicKey.bitString() }
        guard let curve else { throw SSHKeyError.invalidFormat("EC key without curve") }
        return .ecdsa(curve, d: scalar, publicPoint: point)
    }

    /// `ECParameters`: a named-curve OID, or explicit `SpecifiedECDomain` (what LibreSSL's `ssh-keygen -m PEM`
    /// writes), recognised by its prime field; the public-point check then proves the curve is the NIST one.
    static func ecCurve(_ reader: inout DERReader) throws -> SSHKeyAlgorithm {
        if reader.peekTag == DERReader.Tag.oid {
            let oid = try reader.oid()
            guard let curve = KeyOID.curve(oid) else { throw SSHKeyError.unsupportedAlgorithm("EC curve \(oid)") }
            return curve
        }
        var domain = try reader.sequence()
        guard try domain.smallInteger() == 1 else { throw SSHKeyError.unsupportedAlgorithm("EC domain version") }
        var field = try domain.sequence()
        guard try field.oid() == KeyOID.primeField, let curve = KeyOID.curve(prime: try field.integer()) else {
            throw SSHKeyError.unsupportedAlgorithm("explicit EC curve")
        }
        return curve
    }

    /// `PrivateKeyInfo ::= SEQUENCE { version, AlgorithmIdentifier, privateKey OCTET STRING, … }`.
    static func pkcs8(_ der: [UInt8]) throws -> SSHPrivateKey {
        var outer = DERReader(der)
        var seq = try outer.sequence()
        let version = try seq.smallInteger()
        guard version == 0 || version == 1 else { throw SSHKeyError.invalidFormat("unsupported PKCS#8 version") }
        var algorithm = try seq.sequence()
        let oid = try algorithm.oid()
        let privateKey = try seq.octetString()
        switch oid {
        case KeyOID.rsaEncryption:
            return try SSHPrivateKey(components: .rsa(RSAComponents(pkcs1: privateKey)), comment: "")
        case KeyOID.ecPublicKey:
            return try SSHPrivateKey(components: sec1(privateKey, curve: ecCurve(&algorithm)), comment: "")
        case KeyOID.ed25519:
            // RFC 8410: CurvePrivateKey ::= OCTET STRING (the 32-byte seed), wrapped in the outer OCTET STRING.
            var inner = DERReader(privateKey)
            var seed = try inner.octetString()
            defer { seed.wipe() }
            return try SSHPrivateKey(components: .ed25519(seed: seed, publicKey: nil), comment: "")
        default:
            throw SSHKeyError.unsupportedAlgorithm("PKCS#8 algorithm \(oid)")
        }
    }

    // MARK: - Legacy `Proc-Type: 4,ENCRYPTED`

    static func legacy(_ structure: Structure, headers: [String: String], body: [UInt8]) throws -> LegacyEncrypted {
        guard let dekInfo = headers["DEK-Info"] else { throw SSHKeyError.invalidFormat("encrypted PEM without DEK-Info") }
        let parts = dekInfo.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let iv = hexBytes(parts[1]) else { throw SSHKeyError.invalidFormat("bad DEK-Info") }
        let cipherName = parts[0].uppercased()
        let (algorithm, _) = try legacyCipher(cipherName)
        guard iv.count == algorithm.blockSize else { throw SSHKeyError.invalidFormat("bad DEK-Info IV") }
        return LegacyEncrypted(structure: structure, cipherName: cipherName, iv: iv, ciphertext: body)
    }

    static func decrypt(_ legacy: LegacyEncrypted, passphrase: String?) throws -> SSHPrivateKey {
        guard let passphrase, !passphrase.isEmpty else { throw SSHKeyError.passphraseRequired }
        let (algorithm, keyLength) = try legacyCipher(legacy.cipherName)
        var key = evpBytesToKey(password: Array(passphrase.utf8), salt: Array(legacy.iv.prefix(8)), length: keyLength)
        defer { key.wipe() }
        let padded = try KeyCipher.cbc(algorithm, decrypt: true, key: key, iv: legacy.iv, data: legacy.ciphertext)
        var der = try KeyCipher.removePKCS7(padded, blockSize: algorithm.blockSize)
        defer { der.wipe() }
        return try decodeAfterDecryption(legacy.structure, der: der)
    }

    /// OpenSSL `EVP_BytesToKey(MD5, count = 1)`: D_i = MD5(D_{i-1} ‖ password ‖ salt).
    static func evpBytesToKey(password: [UInt8], salt: [UInt8], length: Int) -> [UInt8] {
        var output: [UInt8] = []
        var previous: [UInt8] = []
        while output.count < length {
            previous = [UInt8](Insecure.MD5.hash(data: previous + password + salt))
            output += previous
        }
        previous.wipe()
        return Array(output.prefix(length))
    }

    private static func legacyCipher(_ name: String) throws -> (KeyCipher.Algorithm, Int) {
        switch name {
        case "AES-128-CBC": (.aes, 16)
        case "AES-192-CBC": (.aes, 24)
        case "AES-256-CBC": (.aes, 32)
        case "DES-EDE3-CBC": (.tripleDES, 24)
        default: throw SSHKeyError.unsupportedCipher(name)
        }
    }

    // MARK: - PKCS#8 `ENCRYPTED PRIVATE KEY` (PBES2 + PBKDF2)

    static func decryptPKCS8(_ der: [UInt8], passphrase: String?) throws -> SSHPrivateKey {
        var outer = DERReader(der)
        var seq = try outer.sequence()
        var algorithm = try seq.sequence()
        let scheme = try algorithm.oid()
        guard scheme == KeyOID.pbes2 else { throw SSHKeyError.unsupportedCipher("PKCS#8 encryption \(scheme)") }
        var params = try algorithm.sequence()
        var kdf = try params.sequence()
        let kdfOID = try kdf.oid()
        guard kdfOID == KeyOID.pbkdf2 else { throw SSHKeyError.unsupportedCipher("PKCS#8 KDF \(kdfOID)") }
        var kdfParams = try kdf.sequence()
        let salt = try kdfParams.octetString()
        let iterations = try kdfParams.smallInteger()
        var explicitKeyLength: Int?
        if kdfParams.peekTag == DERReader.Tag.integer { explicitKeyLength = try kdfParams.smallInteger() }
        var prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1)
        if kdfParams.peekTag == DERReader.Tag.sequence {
            var prfSeq = try kdfParams.sequence()
            prf = try pbkdf2PRF(try prfSeq.oid())
        }
        var encryption = try params.sequence()
        let (cipher, keyLength) = try pbes2Cipher(try encryption.oid())
        let iv = try encryption.octetString()
        let ciphertext = try seq.octetString()
        guard let passphrase, !passphrase.isEmpty else { throw SSHKeyError.passphraseRequired }
        if let explicitKeyLength, explicitKeyLength != keyLength { throw SSHKeyError.invalidFormat("PBKDF2 key length mismatch") }
        var key = try KeyCipher.pbkdf2(password: Array(passphrase.utf8), salt: salt, iterations: iterations,
                                       keyLength: keyLength, prf: prf)
        defer { key.wipe() }
        let padded = try KeyCipher.cbc(cipher, decrypt: true, key: key, iv: iv, data: ciphertext)
        var plain = try KeyCipher.removePKCS7(padded, blockSize: cipher.blockSize)
        defer { plain.wipe() }
        return try decodeAfterDecryption(.pkcs8, der: plain)
    }

    private static func pbkdf2PRF(_ oid: String) throws -> CCPseudoRandomAlgorithm {
        switch oid {
        case KeyOID.hmacSHA1: CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1)
        case KeyOID.hmacSHA224: CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA224)
        case KeyOID.hmacSHA256: CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256)
        case KeyOID.hmacSHA384: CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA384)
        case KeyOID.hmacSHA512: CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512)
        default: throw SSHKeyError.unsupportedCipher("PBKDF2 PRF \(oid)")
        }
    }

    private static func pbes2Cipher(_ oid: String) throws -> (KeyCipher.Algorithm, Int) {
        switch oid {
        case KeyOID.aes128CBC: (.aes, 16)
        case KeyOID.aes192CBC: (.aes, 24)
        case KeyOID.aes256CBC: (.aes, 32)
        case KeyOID.desEDE3CBC: (.tripleDES, 24)
        default: throw SSHKeyError.unsupportedCipher("PBES2 cipher \(oid)")
        }
    }

    /// A structural failure right after decryption almost always means the passphrase was wrong.
    private static func decodeAfterDecryption(_ structure: Structure, der: [UInt8]) throws -> SSHPrivateKey {
        do {
            return try decode(structure, der: der)
        } catch SSHKeyError.invalidFormat {
            throw SSHKeyError.wrongPassphrase
        }
    }

    static func hexBytes(_ text: String) -> [UInt8]? {
        let chars = Array(text.utf8)
        guard chars.count.isMultiple(of: 2) else { return nil }
        var output: [UInt8] = []
        output.reserveCapacity(chars.count / 2)
        var index = 0
        while index < chars.count {
            guard let high = hexValue(chars[index]), let low = hexValue(chars[index + 1]) else { return nil }
            output.append(high << 4 | low)
            index += 2
        }
        return output
    }

    private static func hexValue(_ char: UInt8) -> UInt8? {
        switch char {
        case UInt8(ascii: "0") ... UInt8(ascii: "9"): char - UInt8(ascii: "0")
        case UInt8(ascii: "a") ... UInt8(ascii: "f"): char - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A") ... UInt8(ascii: "F"): char - UInt8(ascii: "A") + 10
        default: nil
        }
    }
}
