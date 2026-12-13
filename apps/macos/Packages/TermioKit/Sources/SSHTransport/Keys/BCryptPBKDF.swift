import CryptoKit
import Foundation

/// Blowfish with the Eksblowfish key-schedule helpers used by bcrypt (Schneier 1993; Provos & Mazières 1999).
/// State lives in a raw buffer: these loops run millions of times per key derivation.
final class Blowfish {
    private static let stateWords = 18 + 1024
    private let state: UnsafeMutablePointer<UInt32>
    private var p: UnsafeMutablePointer<UInt32> { state }
    private var s: UnsafeMutablePointer<UInt32> { state + 18 }

    /// Initial state (digits of pi), no key applied.
    init() {
        state = .allocate(capacity: Self.stateWords)
        let tables = [BlowfishTables.p, BlowfishTables.s0, BlowfishTables.s1, BlowfishTables.s2, BlowfishTables.s3]
        var index = 0
        for table in tables {
            for word in table {
                state[index] = word
                index += 1
            }
        }
    }

    /// Standard Blowfish key schedule.
    convenience init(key: [UInt8]) {
        self.init()
        expand0(key: key)
    }

    deinit {
        memset_s(state, Self.stateWords * 4, 0, Self.stateWords * 4)
        state.deallocate()
    }

    @inline(__always)
    private func feistel(_ x: UInt32) -> UInt32 {
        let a = s[Int(x >> 24)]
        let b = s[256 + Int((x >> 16) & 0xFF)]
        let c = s[512 + Int((x >> 8) & 0xFF)]
        let d = s[768 + Int(x & 0xFF)]
        return ((a &+ b) ^ c) &+ d
    }

    @inline(__always)
    func encrypt(_ left: inout UInt32, _ right: inout UInt32) {
        var xl = left ^ p[0]
        var xr = right
        var round = 1
        while round <= 16 {
            xr ^= feistel(xl) ^ p[round]
            xl ^= feistel(xr) ^ p[round + 1]
            round += 2
        }
        left = xr ^ p[17]
        right = xl
    }

    /// Big-endian 32-bit word read cyclically from `data` (OpenBSD `Blowfish_stream2word`).
    @inline(__always)
    private static func streamWord(_ data: UnsafeBufferPointer<UInt8>, _ cursor: inout Int) -> UInt32 {
        var word: UInt32 = 0
        for _ in 0 ..< 4 {
            if cursor >= data.count { cursor = 0 }
            word = (word << 8) | UInt32(data[cursor])
            cursor += 1
        }
        return word
    }

    /// `Blowfish_expand0state`: mixes `key` into P, then re-encrypts the whole state from zero.
    func expand0(key: [UInt8]) {
        key.withUnsafeBufferPointer { keyBuffer in
            var cursor = 0
            for index in 0 ..< 18 { p[index] ^= Self.streamWord(keyBuffer, &cursor) }
        }
        var left: UInt32 = 0, right: UInt32 = 0
        var index = 0
        while index < Self.stateWords {
            encrypt(&left, &right)
            state[index] = left
            state[index + 1] = right
            index += 2
        }
    }

    /// `Blowfish_expandstate`: like `expand0` but XORs `data` words into the chain (salted schedule).
    func expand(data: [UInt8], key: [UInt8]) {
        key.withUnsafeBufferPointer { keyBuffer in
            var cursor = 0
            for index in 0 ..< 18 { p[index] ^= Self.streamWord(keyBuffer, &cursor) }
        }
        data.withUnsafeBufferPointer { dataBuffer in
            var cursor = 0
            var left: UInt32 = 0, right: UInt32 = 0
            var index = 0
            while index < Self.stateWords {
                left ^= Self.streamWord(dataBuffer, &cursor)
                right ^= Self.streamWord(dataBuffer, &cursor)
                encrypt(&left, &right)
                state[index] = left
                state[index + 1] = right
                index += 2
            }
        }
    }

    /// ECB encryption of one 8-byte block (tests).
    func encryptBlock(_ block: [UInt8]) -> [UInt8] {
        var left = block[0 ..< 4].reduce(0) { ($0 << 8) | UInt32($1) }
        var right = block[4 ..< 8].reduce(0) { ($0 << 8) | UInt32($1) }
        encrypt(&left, &right)
        return bigEndianBytes(left) + bigEndianBytes(right)
    }
}

/// OpenBSD `bcrypt_pbkdf` (used by openssh-key-v1 with `kdfname = "bcrypt"`).
enum BCryptPBKDF {
    private static let hashSize = 32
    private static let magic = Array("OxychromaticBlowfishSwatDynamite".utf8)
    /// Upper bound on rounds accepted from a file, so a hostile key cannot hang the app.
    static let maximumRounds = 50000

    static func derive(password: [UInt8], salt: [UInt8], rounds: Int, keyLength: Int) throws -> [UInt8] {
        guard rounds >= 1, rounds <= maximumRounds else { throw SSHKeyError.unsupportedCipher("bcrypt rounds \(rounds)") }
        guard !password.isEmpty else { throw SSHKeyError.passphraseRequired }
        guard !salt.isEmpty, keyLength > 0, keyLength <= hashSize * hashSize else {
            throw SSHKeyError.invalidFormat("bad bcrypt parameters")
        }
        let stride = (keyLength + hashSize - 1) / hashSize
        var amount = (keyLength + stride - 1) / stride
        var sha2pass = [UInt8](SHA512.hash(data: password))
        defer { sha2pass.wipe() }
        var key = [UInt8](repeating: 0, count: keyLength)
        var remaining = keyLength
        var count: UInt32 = 1
        while remaining > 0 {
            let countSalt = salt + bigEndianBytes(count)
            var tmp = hash(sha2pass: sha2pass, sha2salt: [UInt8](SHA512.hash(data: countSalt)))
            var out = tmp
            for _ in 1 ..< rounds {
                tmp = hash(sha2pass: sha2pass, sha2salt: [UInt8](SHA512.hash(data: tmp)))
                for index in 0 ..< hashSize { out[index] ^= tmp[index] }
            }
            amount = min(amount, remaining)
            var written = 0
            while written < amount {
                let destination = written * stride + Int(count - 1)
                if destination >= keyLength { break }
                key[destination] = out[written]
                written += 1
            }
            remaining -= written
            count += 1
            tmp.wipe()
            out.wipe()
        }
        return key
    }

    /// `bcrypt_hash`: Eksblowfish(64 rounds) over the magic string, output words little-endian.
    static func hash(sha2pass: [UInt8], sha2salt: [UInt8]) -> [UInt8] {
        let cipher = Blowfish()
        cipher.expand(data: sha2salt, key: sha2pass)
        for _ in 0 ..< 64 {
            cipher.expand0(key: sha2salt)
            cipher.expand0(key: sha2pass)
        }
        var words = (0 ..< 8).map { index in
            magic[index * 4 ..< index * 4 + 4].reduce(0) { ($0 << 8) | UInt32($1) }
        }
        for _ in 0 ..< 64 {
            var index = 0
            while index < 8 {
                var left = words[index]
                var right = words[index + 1]
                cipher.encrypt(&left, &right)
                words[index] = left
                words[index + 1] = right
                index += 2
            }
        }
        return words.flatMap { Array(bigEndianBytes($0).reversed()) }
    }
}
