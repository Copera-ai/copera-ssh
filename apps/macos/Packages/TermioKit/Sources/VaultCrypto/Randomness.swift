import Foundation
import Security

/// Source of random bytes for generated keys, ids and protocol nonces. Production uses
/// ``SystemRandom``; tests inject a deterministic source to reproduce vectors.
///
/// AES-GCM nonces and ephemeral ECDH keys never come from an injectable source in the public
/// API: they are always fresh from the system CSPRNG, so they cannot be reused by accident.
public protocol RandomSource: Sendable {
    func bytes(_ count: Int) -> Data
}

/// The system CSPRNG (`SecRandomCopyBytes`).
public struct SystemRandom: RandomSource {
    public init() {}

    public func bytes(_ count: Int) -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { buffer -> Int32 in
            guard let base = buffer.baseAddress else { return errSecSuccess }
            return SecRandomCopyBytes(kSecRandomDefault, count, base)
        }
        // A CSPRNG failure is unrecoverable: continuing would produce predictable keys.
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return data
    }
}

/// Secret bytes held in memory (recovery key, item plaintext). The storage is zeroed on
/// deinit. Never logged: `description` is redacted.
public final class SecretBytes: @unchecked Sendable, Equatable, CustomStringConvertible {
    // Immutable after init; the pointer is only read until deinit, so sharing is safe.
    private let storage: UnsafeMutableRawBufferPointer

    public init(_ data: Data) {
        storage = UnsafeMutableRawBufferPointer.allocate(byteCount: max(data.count, 1), alignment: 1)
        data.copyBytes(to: storage.bindMemory(to: UInt8.self), count: data.count)
        count = data.count
    }

    public let count: Int

    deinit {
        if let base = storage.baseAddress { memset_s(base, storage.count, 0, storage.count) }
        storage.deallocate()
    }

    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try body(UnsafeRawBufferPointer(rebasing: storage[0..<count]))
    }

    /// A copy as `Data`. The copy is not zeroed on release; keep its lifetime short.
    public var data: Data { withUnsafeBytes { Data($0) } }

    public var description: String { "SecretBytes(\(count) bytes, redacted)" }

    public static func == (lhs: SecretBytes, rhs: SecretBytes) -> Bool {
        Primitives.constantTimeEqual(lhs.data, rhs.data)
    }
}
