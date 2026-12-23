import Darwin
import Foundation

/// A path on a specific SFTP session.
public struct RemoteFile: Sendable {
    public let client: SFTPClient
    public let path: String

    public init(client: SFTPClient, path: String) {
        self.client = client
        self.path = path
    }
}

extension SFTPClient {
    private struct CopyResult: Sendable {
        var offset: UInt64
        var asked: Int
        var got: Int
    }

    /// Server → server copy, streamed with no temp file: up to `window` chunks in flight, each one
    /// READ from the source and WRITTEN to the destination at the same offset. Works within one
    /// session (same client twice) and across two hosts. The chunk respects both servers' limits.
    /// `onOpen` runs once the destination is open, and so emptied. `isNew`: fails when there is something by then.
    @discardableResult
    public static func copy(
        _ source: RemoteFile, to destination: RemoteFile, mode: UInt32 = 0o644, isNew: Bool = false,
        tuning: SFTPTransferTuning = .automatic, onOpen: (@Sendable () -> Void)? = nil, progress: (@Sendable (Int64) -> Void)? = nil
    ) async throws -> Int64 {
        let readLimit = await source.client.limits?.maxRead
        let writeLimit = await destination.client.limits?.maxWrite
        let limit = [readLimit, writeLimit].compactMap(\.self).min()
        let (window, chunk) = await source.client.plan(tuning, limit: limit)
        let input = try await source.client.open(source.path, flags: .read)
        let output: SFTPHandle
        do {
            output = try await destination.client.openForWriting(destination.path, mode: mode, isNew: isNew)
        } catch {
            await source.client.closeQuietly(input)
            throw error
        }
        onOpen?()
        do {
            let name = RemotePath.lastComponent(source.path)
            let size = try await source.client.fstat(input).size
            let total = try await stream(
                from: RemoteHandle(client: source.client, handle: input), to: RemoteHandle(client: destination.client, handle: output),
                size: Self.readLimit(size), plan: (window, chunk), progress: progress
            )
            try checkComplete(total, of: size, path: source.path)
            try await destination.client.fsync(output)
            try await destination.client.checkStored(total, in: output, name: name)
            try await destination.client.close(output)
            try await source.client.close(input)
            return total
        } catch {
            await destination.client.closeQuietly(output)
            await source.client.closeQuietly(input)
            throw error
        }
    }

    private struct RemoteHandle: Sendable {
        let client: SFTPClient
        let handle: SFTPHandle
    }

    private static func stream(
        from input: RemoteHandle, to output: RemoteHandle, size: UInt64, plan: (window: Int, chunk: Int),
        progress: (@Sendable (Int64) -> Void)?
    ) async throws -> Int64 {
        try await withThrowingTaskGroup(of: CopyResult.self) { group in
            var next: UInt64 = 0
            var retry: [(UInt64, Int)] = []
            var inflight = 0
            var eof = false
            var total: Int64 = 0
            while true {
                while inflight < plan.window {
                    let range: (UInt64, Int)
                    if let pendingRetry = retry.popLast() {
                        range = pendingRetry
                    } else if !eof, next < size {
                        range = (next, Int(min(UInt64(plan.chunk), size - next)))
                        next += UInt64(range.1)
                    } else {
                        break
                    }
                    group.addTask {
                        guard let data = try await input.client.read(input.handle, offset: range.0, length: range.1) else {
                            return CopyResult(offset: range.0, asked: range.1, got: 0)
                        }
                        try await output.client.write(output.handle, offset: range.0, data: data)
                        return CopyResult(offset: range.0, asked: range.1, got: data.count)
                    }
                    inflight += 1
                }
                guard let done = try await group.next() else { break }
                inflight -= 1
                if done.got == 0 { eof = true; continue }
                total += Int64(done.got)
                if done.got < done.asked { retry.append((done.offset + UInt64(done.got), done.asked - done.got)) }
                progress?(total)
                try Task.checkCancellation()
            }
            return total
        }
    }
}

/// This Mac → this Mac, in 1 MiB chunks with progress and cancellation.
enum LocalCopy {
    static func copy(
        from source: String, to destination: String, mode: UInt32, isNew: Bool, onOpen: (@Sendable () -> Void)? = nil,
        progress: @Sendable (Int64) -> Void
    ) async throws {
        let input = Darwin.open(source, O_RDONLY | O_CLOEXEC)
        guard input >= 0 else { throw SFTPError.localError("open \(source)") }
        defer { Darwin.close(input) }
        let output = Darwin.open(destination, O_WRONLY | O_CREAT | (isNew ? O_EXCL : O_TRUNC) | O_CLOEXEC, mode_t(mode))
        if output < 0, isNew, errno == EEXIST { throw SFTPError.destinationExists(destination) }
        guard output >= 0 else { throw SFTPError.localError("open \(destination)") }
        defer { Darwin.close(output) }
        onOpen?()
        var info = Darwin.stat()
        guard Darwin.fstat(input, &info) == 0 else { throw SFTPError.localError("stat \(source)") }
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        var total: Int64 = 0
        while true {
            try Task.checkCancellation()
            let count = buffer.withUnsafeMutableBytes { Darwin.read(input, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw SFTPError.localError("read \(source)") }
            if count == 0 { break }
            var written = 0
            while written < count {
                let result = buffer.withUnsafeBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    return Darwin.write(output, base + written, count - written)
                }
                if result < 0, errno == EINTR { continue }
                guard result > 0 else { throw SFTPError.localError("write \(destination)") }
                written += result
            }
            total += Int64(count)
            progress(total)
            await Task.yield()
        }
        guard total >= Int64(info.st_size) else { throw SFTPError.localError("read \(source)", EIO) } // it shrank
    }
}
