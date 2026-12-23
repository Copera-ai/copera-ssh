import Foundation

/// Argon2 version 0x13 (RFC 9106): Argon2d, Argon2i and Argon2id. Used to decrypt PuTTY PPK v3 keys.
/// Single-threaded; lanes are filled in order, which RFC 9106 permits (segments only reference
/// finished segments of other lanes).
enum Argon2 {
    enum Variant: UInt32, Sendable {
        case argon2d = 0
        case argon2i = 1
        case argon2id = 2
    }

    struct Parameters: Sendable {
        var variant: Variant
        /// Memory in KiB (1 KiB blocks).
        var memoryKiB: Int
        var passes: Int
        var lanes: Int
        var tagLength: Int
    }

    static let version: UInt32 = 0x13
    private static let blockWords = 128
    private static let syncPoints = 4
    /// Upper bounds accepted from files, so a hostile key cannot exhaust memory or hang the app.
    static let maximumMemoryKiB = 1 << 20
    static let maximumPasses = 1000
    /// Memory in KiB times passes: some seconds of work, and far above what PuTTY chooses by itself.
    static let maximumCost = 1 << 22

    static func hash(password: [UInt8], salt: [UInt8], secret: [UInt8] = [], associatedData: [UInt8] = [],
                     parameters: Parameters) throws -> [UInt8] {
        let lanes = parameters.lanes
        guard (1 ... 255).contains(lanes), parameters.passes >= 1, parameters.passes <= maximumPasses,
              parameters.memoryKiB >= 8 * lanes, parameters.memoryKiB <= maximumMemoryKiB,
              parameters.memoryKiB * parameters.passes <= maximumCost,
              parameters.tagLength >= 4, salt.count >= 8
        else { throw SSHKeyError.unsupportedPPKv3Encryption }

        var h0 = Blake2b(outputLength: 64)
        for value in [lanes, parameters.tagLength, parameters.memoryKiB, parameters.passes] { h0.update(le32: UInt32(value)) }
        h0.update(le32: version)
        h0.update(le32: parameters.variant.rawValue)
        for field in [password, salt, secret, associatedData] {
            h0.update(le32: UInt32(field.count))
            h0.update(field)
        }
        var seed = h0.finalize()
        defer { seed.wipe() }

        let segmentLength = parameters.memoryKiB / (syncPoints * lanes)
        let laneLength = segmentLength * syncPoints
        let blockCount = laneLength * lanes
        let memory = UnsafeMutablePointer<UInt64>.allocate(capacity: blockCount * blockWords)
        defer {
            memset_s(memory, blockCount * blockWords * 8, 0, blockCount * blockWords * 8)
            memory.deallocate()
        }
        for lane in 0 ..< lanes {
            for column in 0 ..< 2 {
                var block = variableHash(seed + le32(UInt32(column)) + le32(UInt32(lane)), length: 1024)
                load(block, into: memory + (lane * laneLength + column) * blockWords)
                block.wipe()
            }
        }
        let filler = Filler(memory: memory, parameters: parameters, segmentLength: segmentLength,
                            laneLength: laneLength, blockCount: blockCount)
        for pass in 0 ..< parameters.passes {
            for slice in 0 ..< syncPoints {
                for lane in 0 ..< lanes { filler.fillSegment(pass: pass, slice: slice, lane: lane) }
            }
        }
        var final = [UInt64](repeating: 0, count: blockWords)
        for lane in 0 ..< lanes {
            let last = memory + (lane * laneLength + laneLength - 1) * blockWords
            for index in 0 ..< blockWords { final[index] ^= last[index] }
        }
        var finalBytes = final.flatMap { word in (0 ..< 8).map { UInt8(truncatingIfNeeded: word >> UInt64($0 * 8)) } }
        defer { finalBytes.wipe() }
        return variableHash(finalBytes, length: parameters.tagLength)
    }

    /// H′ (RFC 9106 §3.3): variable-length BLAKE2b.
    static func variableHash(_ input: [UInt8], length: Int) -> [UInt8] {
        let prefixed = le32(UInt32(length)) + input
        if length <= 64 { return Blake2b.hash(prefixed, outputLength: length) }
        let rounds = (length + 31) / 32 - 2
        var current = Blake2b.hash(prefixed)
        var output = Array(current[0 ..< 32])
        for _ in 1 ..< rounds {
            current = Blake2b.hash(current)
            output += current[0 ..< 32]
        }
        output += Blake2b.hash(current, outputLength: length - 32 * rounds)
        return output
    }

    static func le32(_ value: UInt32) -> [UInt8] {
        Array(bigEndianBytes(value).reversed())
    }

    private static func load(_ bytes: [UInt8], into block: UnsafeMutablePointer<UInt64>) {
        for index in 0 ..< blockWords {
            var word: UInt64 = 0
            for byte in 0 ..< 8 { word |= UInt64(bytes[index * 8 + byte]) << UInt64(byte * 8) }
            block[index] = word
        }
    }

    /// Segment filling (the reference implementation's `fill_segment` / `index_alpha`).
    private struct Filler {
        let memory: UnsafeMutablePointer<UInt64>
        let parameters: Parameters
        let segmentLength: Int
        let laneLength: Int
        let blockCount: Int

        func fillSegment(pass: Int, slice: Int, lane: Int) {
            let variant = parameters.variant
            let independent = variant == .argon2i || (variant == .argon2id && pass == 0 && slice < 2)
            let zero = UnsafeMutablePointer<UInt64>.allocate(capacity: blockWords * 5)
            defer { zero.deallocate() }
            zero.initialize(repeating: 0, count: blockWords * 5)
            let input = zero + blockWords
            let addresses = zero + 2 * blockWords
            let scratch = zero + 3 * blockWords
            if independent {
                let header = [pass, lane, slice, blockCount, parameters.passes, Int(variant.rawValue)]
                for (index, value) in header.enumerated() { input[index] = UInt64(value) }
            }
            func nextAddresses() {
                input[6] &+= 1
                Argon2.compress(previous: zero, reference: input, into: addresses, xor: false, scratch: scratch)
                Argon2.compress(previous: zero, reference: addresses, into: addresses, xor: false, scratch: scratch)
            }
            var start = 0
            if pass == 0, slice == 0 {
                start = 2
                if independent { nextAddresses() }
            }
            var current = lane * laneLength + slice * segmentLength + start
            var previous = current % laneLength == 0 ? current + laneLength - 1 : current - 1
            for index in start ..< segmentLength {
                if current % laneLength == 1 { previous = current - 1 }
                let pseudoRandom: UInt64
                if independent {
                    if index % blockWords == 0 { nextAddresses() }
                    pseudoRandom = addresses[index % blockWords]
                } else {
                    pseudoRandom = memory[previous * blockWords]
                }
                var referenceLane = Int((pseudoRandom >> 32) % UInt64(parameters.lanes))
                if pass == 0, slice == 0 { referenceLane = lane }
                let referenceIndex = alpha(pass: pass, slice: slice, index: index,
                                           random: pseudoRandom & 0xFFFF_FFFF, sameLane: referenceLane == lane)
                Argon2.compress(previous: memory + previous * blockWords,
                                reference: memory + (referenceLane * laneLength + referenceIndex) * blockWords,
                                into: memory + current * blockWords, xor: pass != 0, scratch: scratch)
                current += 1
                previous += 1
            }
        }

        private func alpha(pass: Int, slice: Int, index: Int, random: UInt64, sameLane: Bool) -> Int {
            let areaSize: Int
            if pass == 0 {
                if slice == 0 {
                    areaSize = index - 1
                } else if sameLane {
                    areaSize = slice * segmentLength + index - 1
                } else {
                    areaSize = slice * segmentLength + (index == 0 ? -1 : 0)
                }
            } else if sameLane {
                areaSize = laneLength - segmentLength + index - 1
            } else {
                areaSize = laneLength - segmentLength + (index == 0 ? -1 : 0)
            }
            var relative = (random &* random) >> 32
            relative = UInt64(areaSize) - 1 - ((UInt64(areaSize) &* relative) >> 32)
            let start = pass == 0 ? 0 : (slice == syncPoints - 1 ? 0 : (slice + 1) * segmentLength)
            return (start + Int(relative)) % laneLength
        }
    }

    /// Word indices of the 16 BLAKE2 rounds of P: 8 rows of 16 words, then 8 column pairs.
    private static let roundIndices: [[Int]] = {
        var rounds: [[Int]] = []
        for row in 0 ..< 8 {
            rounds.append((0 ..< 16).map { row * 16 + $0 })
        }
        for column in 0 ..< 8 {
            var indices: [Int] = []
            for step in 0 ..< 8 {
                let base: Int = column * 2 + step * 16
                indices.append(base)
                indices.append(base + 1)
            }
            rounds.append(indices)
        }
        return rounds
    }()

    /// Compression function G (RFC 9106 §3.5), optionally XOR-ing into the existing block (passes ≥ 2).
    /// `scratch` must hold 2 × 128 words.
    static func compress(previous: UnsafePointer<UInt64>, reference: UnsafePointer<UInt64>,
                         into next: UnsafeMutablePointer<UInt64>, xor: Bool, scratch: UnsafeMutablePointer<UInt64>) {
        let r = scratch
        let tmp = scratch + blockWords
        for index in 0 ..< blockWords {
            r[index] = previous[index] ^ reference[index]
            tmp[index] = xor ? r[index] ^ next[index] : r[index]
        }
        for indices in roundIndices { permute(r, indices) }
        for index in 0 ..< blockWords { next[index] = tmp[index] ^ r[index] }
    }

    /// BLAKE2 round without message, over 16 words given by index.
    private static func permute(_ v: UnsafeMutablePointer<UInt64>, _ i: [Int]) {
        mix(v, i[0], i[4], i[8], i[12])
        mix(v, i[1], i[5], i[9], i[13])
        mix(v, i[2], i[6], i[10], i[14])
        mix(v, i[3], i[7], i[11], i[15])
        mix(v, i[0], i[5], i[10], i[15])
        mix(v, i[1], i[6], i[11], i[12])
        mix(v, i[2], i[7], i[8], i[13])
        mix(v, i[3], i[4], i[9], i[14])
    }

    @inline(__always)
    private static func mix(_ v: UnsafeMutablePointer<UInt64>, _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
        func mul(_ x: UInt64, _ y: UInt64) -> UInt64 { 2 &* (x & 0xFFFF_FFFF) &* (y & 0xFFFF_FFFF) }
        v[a] = v[a] &+ v[b] &+ mul(v[a], v[b])
        v[d] = (v[d] ^ v[a]).rotatedRight(32)
        v[c] = v[c] &+ v[d] &+ mul(v[c], v[d])
        v[b] = (v[b] ^ v[c]).rotatedRight(24)
        v[a] = v[a] &+ v[b] &+ mul(v[a], v[b])
        v[d] = (v[d] ^ v[a]).rotatedRight(16)
        v[c] = v[c] &+ v[d] &+ mul(v[c], v[d])
        v[b] = (v[b] ^ v[c]).rotatedRight(63)
    }
}
