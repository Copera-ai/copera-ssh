import Darwin
import Foundation

/// Pipelining knobs. nil picks the S6 defaults: 16 × `limits.maxRead/maxWrite` when the server
/// offers `limits@openssh.com` (430/445 MB/s in the spike), otherwise 64 × 32 KiB.
public struct SFTPTransferTuning: Sendable, Equatable {
    /// Requests in flight.
    public var window: Int?
    /// Bytes per READ/WRITE, always clamped to the server's limits (32 KiB without them).
    public var chunkSize: Int?

    public init(window: Int? = nil, chunkSize: Int? = nil) {
        self.window = window
        self.chunkSize = chunkSize
    }

    public static let automatic = SFTPTransferTuning()
}

extension SFTPClient {
    static let specSafeChunk = 32 * 1024

    /// Effective (window, chunk) for a direction.
    func plan(_ tuning: SFTPTransferTuning, limit: UInt64?) -> (window: Int, chunk: Int) {
        let serverMax = limit.flatMap { $0 > 0 ? Int(clamping: $0) : nil }
        let defaultWindow = serverMax == nil ? 64 : 16
        let defaultChunk = serverMax ?? Self.specSafeChunk
        let chunk = min(tuning.chunkSize ?? defaultChunk, serverMax ?? Self.specSafeChunk)
        return (max(1, tuning.window ?? defaultWindow), max(1, chunk))
    }

    /// Closes a handle even when the calling task is cancelled.
    nonisolated func closeQuietly(_ handle: SFTPHandle) async {
        await Task { try? await self.close(handle) }.value
    }

    /// Pipelined download into `localPath` (created or truncated, mode 0644). Keeps `window` READs in
    /// flight, writes each reply at its offset with pwrite (replies may arrive in any order) and
    /// re-requests the tail of short reads. `progress` receives the running byte total. `onOpen` runs
    /// once the destination is open, and so emptied. `isNew`: fails when there is something by then. Fewer bytes than the server announced are a failure.
    @discardableResult
    public nonisolated func download(
        _ remotePath: String, to localPath: String, isNew: Bool = false, tuning: SFTPTransferTuning = .automatic,
        onOpen: (@Sendable () -> Void)? = nil, progress: (@Sendable (Int64) -> Void)? = nil
    ) async throws -> Int64 {
        let (window, chunk) = await plan(tuning, limit: limits?.maxRead)
        let handle = try await open(remotePath, flags: .read)
        let fd = Darwin.open(localPath, O_WRONLY | O_CREAT | (isNew ? O_EXCL : O_TRUNC) | O_CLOEXEC, 0o644)
        guard fd >= 0 else {
            let code = errno
            await closeQuietly(handle)
            if isNew, code == EEXIST { throw SFTPError.destinationExists(localPath) }
            throw SFTPError.localError("open \(localPath)", code)
        }
        defer { Darwin.close(fd) }
        onOpen?()
        do {
            let size = try await fstat(handle).size
            let pipeline = Pipeline(handle: handle, fd: fd, size: Self.readLimit(size), window: window, chunk: chunk)
            let total = try await pipelinedRead(pipeline, progress: progress)
            try Self.checkComplete(total, of: size, path: remotePath)
            try await close(handle)
            return total
        } catch {
            await closeQuietly(handle)
            throw error
        }
    }

    /// How far to read: to the end when the size is unknown, or 0 as system files often claim.
    static func readLimit(_ size: UInt64?) -> UInt64 {
        guard let size, size > 0 else { return .max }
        return size
    }

    /// In Linux's `/sys` every file says 4096 bytes and holds a few.
    static func checkComplete(_ total: Int64, of size: UInt64?, path: String) throws {
        guard let size, UInt64(total) < size, !path.hasPrefix("/sys/") else { return }
        let name = RemotePath.lastComponent(path)
        throw SFTPError.failure("The server sent only \(total) of the \(size) bytes of \(name)")
    }

    /// Compares what the server stored with what it was sent. Only plain files have a size that tells.
    nonisolated func checkStored(_ total: Int64, in handle: SFTPHandle, name: String) async throws {
        let attributes = try await fstat(handle)
        guard attributes.kind == .file, let stored = attributes.size, stored != UInt64(total) else { return }
        throw SFTPError.failure("The server stored \(stored) of the \(total) bytes of \(name)")
    }

    /// One pipelined copy: the remote handle, the local descriptor and the plan.
    private struct Pipeline: Sendable {
        let handle: SFTPHandle
        let fd: Int32
        let size: UInt64
        let window: Int
        let chunk: Int
    }

    private struct ReadResult: Sendable {
        var offset: UInt64
        var asked: Int
        var got: Int
    }

    private nonisolated func pipelinedRead(_ job: Pipeline, progress: (@Sendable (Int64) -> Void)?) async throws -> Int64 {
        let (handle, fd, size, window, chunk) = (job.handle, job.fd, job.size, job.window, job.chunk)
        return try await withThrowingTaskGroup(of: ReadResult.self) { group in
            var next: UInt64 = 0
            var retry: [(UInt64, Int)] = []
            var inflight = 0
            var eof = false
            var total: Int64 = 0
            while true {
                while inflight < window {
                    let range: (UInt64, Int)
                    if let pendingRetry = retry.popLast() {
                        range = pendingRetry
                    } else if !eof, next < size {
                        range = (next, Int(min(UInt64(chunk), size - next)))
                        next += UInt64(range.1)
                    } else {
                        break
                    }
                    group.addTask { try await self.readChunk(handle, fd: fd, offset: range.0, length: range.1) }
                    inflight += 1
                }
                guard let done = try await group.next() else { break }
                inflight -= 1
                if done.got == 0 { eof = true; continue } // the file shrank, or an unknown size hit EOF
                total += Int64(done.got)
                if done.got < done.asked {
                    retry.append((done.offset + UInt64(done.got), done.asked - done.got))
                }
                progress?(total)
                try Task.checkCancellation() // throwing cancels the remaining children
            }
            return total
        }
    }

    private nonisolated func readChunk(_ handle: SFTPHandle, fd: Int32, offset: UInt64, length: Int) async throws -> ReadResult {
        guard let data = try await read(handle, offset: offset, length: length) else {
            return ReadResult(offset: offset, asked: length, got: 0)
        }
        let written = data.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, off_t(offset)) }
        guard written == data.count else { throw SFTPError.localError("write") }
        return ReadResult(offset: offset, asked: length, got: written)
    }

    /// Pipelined upload from `localPath` (remote file created or truncated with `mode`). Each child
    /// preads its chunk straight into the WRITE packet buffer. `fsync@openssh.com` runs at the end
    /// when `sync` is true and the server offers it. `isNew` and `onOpen` as for a download.
    @discardableResult
    public nonisolated func upload(
        _ localPath: String, to remotePath: String, mode: UInt32 = 0o644, isNew: Bool = false, sync: Bool = true,
        tuning: SFTPTransferTuning = .automatic, onOpen: (@Sendable () -> Void)? = nil, progress: (@Sendable (Int64) -> Void)? = nil
    ) async throws -> Int64 {
        let (window, chunk) = await plan(tuning, limit: limits?.maxWrite)
        let fd = Darwin.open(localPath, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw SFTPError.localError("open \(localPath)") }
        defer { Darwin.close(fd) }
        var info = Darwin.stat()
        guard Darwin.fstat(fd, &info) == 0 else { throw SFTPError.localError("stat \(localPath)") }
        let size = UInt64(info.st_size)
        let handle = try await openForWriting(remotePath, mode: mode, isNew: isNew)
        onOpen?()
        do {
            let pipeline = Pipeline(handle: handle, fd: fd, size: size, window: window, chunk: chunk)
            let total = try await pipelinedWrite(pipeline, progress: progress)
            if sync { try await fsync(handle) }
            try await checkStored(total, in: handle, name: RemotePath.lastComponent(remotePath))
            try await close(handle)
            return total
        } catch {
            await closeQuietly(handle)
            throw error
        }
    }

    /// Creates or empties a file. When it has to be new the server makes sure of it, also against
    /// another connection that creates it at the same time.
    nonisolated func openForWriting(_ path: String, mode: UInt32, isNew: Bool) async throws -> SFTPHandle {
        do {
            return try await open(
                path, flags: [.write, .create, isNew ? .exclusive : .truncate], attributes: SFTPAttributes(permissions: mode)
            )
        } catch let error as SFTPError where isNew && !error.isConnectionLoss {
            // SFTP has no code of its own for this.
            if try await lstatIfExists(path) != nil { throw SFTPError.destinationExists(path) }
            throw error
        }
    }

    private nonisolated func pipelinedWrite(_ job: Pipeline, progress: (@Sendable (Int64) -> Void)?) async throws -> Int64 {
        let (handle, fd, size, window, chunk) = (job.handle, job.fd, job.size, job.window, job.chunk)
        return try await withThrowingTaskGroup(of: Int.self) { group in
            var next: UInt64 = 0
            var inflight = 0
            var total: Int64 = 0
            while true {
                while inflight < window, next < size {
                    let offset = next
                    let length = Int(min(UInt64(chunk), size - next))
                    next += UInt64(length)
                    group.addTask { try await self.writeChunk(handle, fd: fd, offset: offset, length: length) }
                    inflight += 1
                }
                guard let done = try await group.next() else { break }
                inflight -= 1
                total += Int64(done)
                progress?(total)
                try Task.checkCancellation()
            }
            return total
        }
    }

    /// Builds the WRITE packet in one uninitialized buffer and preads the chunk straight into it
    /// (no zero fill: a per-byte fill costs ~8x upload speed in Debug builds).
    private nonisolated func writeChunk(_ handle: SFTPHandle, fd: Int32, offset: UInt64, length: Int) async throws -> Int {
        var header = PacketWriter(type: FXP.write, capacity: handle.bytes.count + 16)
        header.string(handle.bytes)
        header.u64(offset)
        header.u32(UInt32(length))
        let head = header.bytes
        let total = head.count + length
        var readError: Int32 = 0
        let packet = [UInt8](unsafeUninitializedCapacity: total) { buffer, initialized in
            initialized = 0
            guard let base = buffer.baseAddress else { return }
            head.withUnsafeBufferPointer { source in
                if let from = source.baseAddress { base.update(from: from, count: head.count) }
            }
            let got = pread(fd, base + head.count, length, off_t(offset))
            guard got == length else {
                readError = got < 0 ? errno : EIO // EIO: the file shrank while uploading
                return
            }
            let packetLength = UInt32(total - 4)
            base[0] = UInt8(packetLength >> 24)
            base[1] = UInt8(truncatingIfNeeded: packetLength >> 16)
            base[2] = UInt8(truncatingIfNeeded: packetLength >> 8)
            base[3] = UInt8(truncatingIfNeeded: packetLength)
            initialized = total
        }
        guard readError == 0, packet.count == total else { throw SFTPError.localError("read", readError == 0 ? EIO : readError) }
        try checkStatus(await send(packet))
        return length
    }
}
