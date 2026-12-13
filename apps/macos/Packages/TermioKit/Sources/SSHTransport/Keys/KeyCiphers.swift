import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Symmetric primitives for private-key containers (platform crypto only: CommonCrypto + CryptoKit).
enum KeyCipher {
    enum Algorithm {
        case aes
        case tripleDES

        var ccAlgorithm: CCAlgorithm {
            switch self {
            case .aes: CCAlgorithm(kCCAlgorithmAES)
            case .tripleDES: CCAlgorithm(kCCAlgorithm3DES)
            }
        }

        var blockSize: Int {
            switch self {
            case .aes: kCCBlockSizeAES128
            case .tripleDES: kCCBlockSize3DES
            }
        }
    }

    /// AES-CTR (big-endian 128-bit counter, as OpenSSH `aes*-ctr`); encrypt and decrypt are the same.
    static func aesCTR(key: [UInt8], iv: [UInt8], data: [UInt8]) throws -> [UInt8] {
        try run(mode: CCMode(kCCModeCTR), algorithm: .aes, operation: CCOperation(kCCEncrypt), key: key, iv: iv, data: data)
    }

    /// CBC without padding (callers handle block alignment / PKCS#7 themselves).
    static func cbc(_ algorithm: Algorithm, decrypt: Bool, key: [UInt8], iv: [UInt8], data: [UInt8]) throws -> [UInt8] {
        guard data.count % algorithm.blockSize == 0 else { throw SSHKeyError.invalidFormat("ciphertext not block aligned") }
        let operation = CCOperation(decrypt ? kCCDecrypt : kCCEncrypt)
        return try run(mode: CCMode(kCCModeCBC), algorithm: algorithm, operation: operation, key: key, iv: iv, data: data)
    }

    /// Strips PKCS#7 padding; any failure means a wrong key (`wrongPassphrase`).
    static func removePKCS7(_ data: [UInt8], blockSize: Int) throws -> [UInt8] {
        guard let last = data.last, last >= 1, Int(last) <= blockSize, Int(last) <= data.count,
              data.suffix(Int(last)).allSatisfy({ $0 == last })
        else { throw SSHKeyError.wrongPassphrase }
        return Array(data.dropLast(Int(last)))
    }

    /// `aes256-gcm@openssh.com`: 12-byte IV from the KDF, 16-byte tag after the ciphertext, no AAD.
    static func aesGCMOpen(key: [UInt8], iv: [UInt8], ciphertext: [UInt8], tag: [UInt8]) throws -> [UInt8] {
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv), ciphertext: ciphertext, tag: tag)
            return [UInt8](try AES.GCM.open(box, using: SymmetricKey(data: key)))
        } catch {
            throw SSHKeyError.wrongPassphrase
        }
    }

    /// PBKDF2 for PKCS#8 PBES2.
    static func pbkdf2(password: [UInt8], salt: [UInt8], iterations: Int, keyLength: Int, prf: CCPseudoRandomAlgorithm) throws -> [UInt8] {
        guard iterations >= 1, iterations <= 10_000_000 else { throw SSHKeyError.unsupportedCipher("PBKDF2 iteration count") }
        var output = [UInt8](repeating: 0, count: keyLength)
        let status = password.withUnsafeBufferPointer { pass in
            pass.withMemoryRebound(to: Int8.self) { passChars in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), passChars.baseAddress, password.count,
                                     salt, salt.count, prf, UInt32(iterations), &output, keyLength)
            }
        }
        guard status == kCCSuccess else { throw SSHKeyError.cryptoFailure("PBKDF2") }
        return output
    }

    // swiftlint:disable:next function_parameter_count
    private static func run(mode: CCMode, algorithm: Algorithm, operation: CCOperation,
                            key: [UInt8], iv: [UInt8], data: [UInt8]) throws -> [UInt8] {
        guard iv.count == algorithm.blockSize else { throw SSHKeyError.invalidFormat("bad IV length") }
        var cryptor: CCCryptorRef?
        let options = mode == CCMode(kCCModeCTR) ? CCModeOptions(kCCModeOptionCTR_BE) : 0
        var status = CCCryptorCreateWithMode(operation, mode, algorithm.ccAlgorithm, CCPadding(ccNoPadding),
                                             iv, key, key.count, nil, 0, 0, options, &cryptor)
        guard status == kCCSuccess, let cryptor else { throw SSHKeyError.cryptoFailure("cipher setup") }
        defer { CCCryptorRelease(cryptor) }
        var output = [UInt8](repeating: 0, count: data.count + algorithm.blockSize)
        var moved = 0
        status = CCCryptorUpdate(cryptor, data, data.count, &output, output.count, &moved)
        guard status == kCCSuccess else { throw SSHKeyError.cryptoFailure("cipher update") }
        var finalMoved = 0
        status = output.withUnsafeMutableBufferPointer { buffer in
            CCCryptorFinal(cryptor, buffer.baseAddress! + moved, buffer.count - moved, &finalMoved)
        }
        guard status == kCCSuccess else { throw SSHKeyError.cryptoFailure("cipher final") }
        return Array(output[0 ..< moved + finalMoved])
    }

    static func random(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return bytes
    }
}
