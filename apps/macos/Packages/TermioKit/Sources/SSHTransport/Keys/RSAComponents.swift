import Foundation
import Security

/// RSA private key fields as unsigned big-endian magnitudes (OpenSSH / agent order: n, e, d, iqmp, p, q).
struct RSAComponents {
    var n: [UInt8]
    var e: [UInt8]
    var d: [UInt8]
    /// q⁻¹ mod p (PKCS#1 `coefficient`).
    var iqmp: [UInt8]
    var p: [UInt8]
    var q: [UInt8]

    /// OpenSSH refuses RSA moduli under 1024 bits (SSH_RSA_MINIMUM_MODULUS_SIZE).
    static let minimumBits = 1024
    static let maximumBits = 16384

    /// Sanity checks that catch a wrong decryption or a mangled file: sizes and n = p·q.
    func validate() throws {
        let fields = [n, e, d, iqmp, p, q].map { Array($0.drop { $0 == 0 }) }
        guard fields.allSatisfy({ !$0.isEmpty }) else { throw SSHKeyError.invalidKey("RSA field is zero") }
        let bits = Self.bitLength(fields[0])
        guard bits >= Self.minimumBits else { throw SSHKeyError.invalidKey("RSA keys under 1024 bits are not supported") }
        guard bits <= Self.maximumBits else { throw SSHKeyError.invalidKey("RSA modulus too large") }
        guard fields[1].count <= 8 else { throw SSHKeyError.invalidKey("RSA public exponent too large") }
        guard Self.multiply(fields[4], fields[5]) == fields[0] else {
            throw SSHKeyError.invalidKey("RSA primes do not match the modulus")
        }
    }

    /// Parses a PKCS#1 `RSAPrivateKey` (two-prime, version 0).
    init(pkcs1 der: [UInt8]) throws {
        var outer = DERReader(der)
        var seq = try outer.sequence()
        guard try seq.smallInteger() == 0 else { throw SSHKeyError.unsupportedAlgorithm("multi-prime RSA") }
        n = try seq.integer()
        e = try seq.integer()
        d = try seq.integer()
        p = try seq.integer()
        q = try seq.integer()
        _ = try seq.integer() // dP
        _ = try seq.integer() // dQ
        iqmp = try seq.integer()
    }

    init(n: [UInt8], e: [UInt8], d: [UInt8], iqmp: [UInt8], p: [UInt8], q: [UInt8]) {
        self.n = n
        self.e = e
        self.d = d
        self.iqmp = iqmp
        self.p = p
        self.q = q
    }

    /// Generates a key with `SecKeyCreateRandomKey` and reads its PKCS#1 export.
    static func generate(bits: Int) throws -> RSAComponents {
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits: bits,
            kSecAttrIsPermanent: false,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw SSHKeyError.cryptoFailure("RSA key generation failed")
        }
        guard let exported = SecKeyCopyExternalRepresentation(key, &error) as Data? else {
            throw SSHKeyError.cryptoFailure("RSA key export failed")
        }
        var der = [UInt8](exported)
        defer { der.wipe() }
        return try RSAComponents(pkcs1: der)
    }

    // MARK: - Tiny bignum helpers (validation only; not constant time, inputs are the user's own key)

    static func bitLength(_ magnitude: [UInt8]) -> Int {
        guard let first = magnitude.first(where: { $0 != 0 }), let index = magnitude.firstIndex(of: first) else { return 0 }
        return (magnitude.count - index - 1) * 8 + (8 - first.leadingZeroBitCount)
    }

    /// Schoolbook product of two big-endian magnitudes, result without leading zeros.
    static func multiply(_ lhs: [UInt8], _ rhs: [UInt8]) -> [UInt8] {
        let left = limbs(lhs), right = limbs(rhs)
        var result = [UInt32](repeating: 0, count: left.count + right.count)
        for (i, a) in left.enumerated() {
            var carry: UInt64 = 0
            for (j, b) in right.enumerated() {
                let sum = UInt64(a) * UInt64(b) + UInt64(result[i + j]) + carry
                result[i + j] = UInt32(truncatingIfNeeded: sum)
                carry = sum >> 32
            }
            result[i + right.count] = UInt32(carry)
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(result.count * 4)
        for limb in result.reversed() {
            bytes += [UInt8(limb >> 24 & 0xFF), UInt8(limb >> 16 & 0xFF), UInt8(limb >> 8 & 0xFF), UInt8(limb & 0xFF)]
        }
        return Array(bytes.drop { $0 == 0 })
    }

    /// Little-endian 32-bit limbs.
    private static func limbs(_ magnitude: [UInt8]) -> [UInt32] {
        var output: [UInt32] = []
        var index = magnitude.count
        while index > 0 {
            let start = max(0, index - 4)
            output.append(magnitude[start ..< index].reduce(0) { ($0 << 8) | UInt32($1) })
            index = start
        }
        return output
    }
}
