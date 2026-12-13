import Foundation

/// Immutable heap buffer for secret key material, zeroed when released.
///
/// Swift arrays and `Data` may be copied by the runtime before they reach this container, so
/// zeroing is best effort: the key layer wipes its own temporary buffers as it goes, and long-lived
/// secrets only exist here. Never log the contents.
public final class SecretBytes: @unchecked Sendable, Equatable {
    // Written once in init, read-only afterwards: safe to share across threads.
    private let buffer: UnsafeMutableRawBufferPointer

    /// Copies `bytes` into the secure buffer. The caller should wipe its own copy.
    public init(_ bytes: some Collection<UInt8>) {
        buffer = .allocate(byteCount: max(bytes.count, 1), alignment: 16)
        buffer.initializeMemory(as: UInt8.self, repeating: 0)
        _ = UnsafeMutableRawBufferPointer(rebasing: buffer[0 ..< bytes.count]).initializeMemory(as: UInt8.self, from: bytes)
        count = bytes.count
    }

    /// Moves `bytes` in and wipes the source array.
    convenience init(consuming bytes: inout [UInt8]) {
        self.init(bytes)
        bytes.wipe()
    }

    deinit {
        memset_s(buffer.baseAddress, buffer.count, 0, buffer.count)
        buffer.deallocate()
    }

    public let count: Int

    /// Gives temporary read access to the secret bytes (e.g. to write them to the agent socket).
    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try body(UnsafeRawBufferPointer(rebasing: buffer[0 ..< count]))
    }

    /// Internal copy for parsing; callers wipe it when done.
    var bytes: [UInt8] {
        withUnsafeBytes { Array($0) }
    }

    /// Constant-time comparison.
    public static func == (lhs: SecretBytes, rhs: SecretBytes) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return lhs.withUnsafeBytes { left in
            rhs.withUnsafeBytes { right in constantTimeEqual(left, right) }
        }
    }
}

func constantTimeEqual(_ lhs: some Collection<UInt8>, _ rhs: some Collection<UInt8>) -> Bool {
    guard lhs.count == rhs.count else { return false }
    var diff: UInt8 = 0
    for (left, right) in zip(lhs, rhs) { diff |= left ^ right }
    return diff == 0
}

extension Array where Element == UInt8 {
    /// Overwrites the array with zeros and empties it (best effort, see `SecretBytes`).
    mutating func wipe() {
        withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress { memset_s(base, raw.count, 0, raw.count) }
        }
        removeAll()
    }
}
