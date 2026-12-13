import Darwin
import Foundation

struct TransferOptions: Sendable {
    /// Requests in flight.
    var window = 64
    /// Bytes per READ/WRITE. Clamped to limits@openssh.com when the server offers it.
    var chunk = 32 * 1024
}

extension SFTPChannel {
    private func clamp(_ chunk: Int, _ limit: UInt64?) -> Int {
        guard let limit, limit > 0 else { return min(chunk, 32 * 1024) } // spec-safe default without limits
        return min(chunk, Int(limit))
    }

    /// Pipelined download: keeps `window` READs in flight (task group, one child per request),
    /// writes each reply at its offset with pwrite (replies may arrive in any order), and
    /// re-requests the tail of short reads.
    @discardableResult
    nonisolated func download(_ remote: String, to local: String, options: TransferOptions = .init(),
                              progress: (@Sendable (Int64) -> Void)? = nil) async throws -> Int64 {
        let chunk = await clamp(options.chunk, limits?.maxRead)
        let handle = try await open(remote, flags: .read)
        let fd = Darwin.open(local, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else { try? await closeHandle(handle); throw SFTPError.local("open \(local)", errno) }
        defer { Darwin.close(fd) }
        do {
            let size = try await fstat(handle).size ?? UInt64.max // unknown size: read until EOF
            var total: Int64 = 0
            try await withThrowingTaskGroup(of: (offset: UInt64, asked: Int, got: Int).self) { group in
                var next: UInt64 = 0
                var retry: [(UInt64, Int)] = []
                var inflight = 0
                var eof = false
                while true {
                    while inflight < options.window {
                        let range: (UInt64, Int)
                        if let r = retry.popLast() { range = r }
                        else if !eof, next < size { range = (next, Int(min(UInt64(chunk), size - next))); next += UInt64(range.1) }
                        else { break }
                        group.addTask {
                            guard let data = try await self.read(handle, offset: range.0, length: range.1) else {
                                return (range.0, range.1, 0)
                            }
                            let n = data.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, off_t(range.0)) }
                            guard n == data.count else { throw SFTPError.local("pwrite", errno) }
                            return (range.0, range.1, n)
                        }
                        inflight += 1
                    }
                    guard let done = try await group.next() else { break }
                    inflight -= 1
                    if done.got == 0 { eof = true; continue } // file shrank, or unknown size reached EOF
                    total += Int64(done.got)
                    if done.got < done.asked { retry.append((done.offset + UInt64(done.got), done.asked - done.got)) }
                    progress?(total)
                    try Task.checkCancellation() // throwing cancels the remaining children
                }
            }
            try await closeHandle(handle)
            return total
        } catch {
            try? await closeHandle(handle)
            throw error
        }
    }

    /// Pipelined upload: each child preads its chunk straight into the WRITE packet buffer.
    @discardableResult
    nonisolated func upload(_ local: String, to remote: String, options: TransferOptions = .init(),
                            progress: (@Sendable (Int64) -> Void)? = nil) async throws -> Int64 {
        let chunk = await clamp(options.chunk, limits?.maxWrite)
        let fd = Darwin.open(local, O_RDONLY)
        guard fd >= 0 else { throw SFTPError.local("open \(local)", errno) }
        defer { Darwin.close(fd) }
        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0 else { throw SFTPError.local("fstat", errno) }
        let size = UInt64(st.st_size)
        let handle = try await open(remote, flags: [.write, .create, .truncate], attrs: FileAttributes(permissions: 0o644))
        do {
            var total: Int64 = 0
            try await withThrowingTaskGroup(of: Int.self) { group in
                var next: UInt64 = 0
                var inflight = 0
                while true {
                    while inflight < options.window, next < size {
                        let offset = next, len = Int(min(UInt64(chunk), size - next))
                        next += UInt64(len)
                        group.addTask {
                            var w = PacketWriter(type: FXP.write, capacity: handle.count + len + 16)
                            w.string(handle)
                            w.u64(offset)
                            w.u32(UInt32(len))
                            let head = w.bytes.count
                            w.bytes.append(contentsOf: repeatElement(0, count: len))
                            let n = w.bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + head, len, off_t(offset)) }
                            guard n == len else { throw SFTPError.local("pread", errno) }
                            try self.checkStatus(await self.send(w.finish()))
                            return len
                        }
                        inflight += 1
                    }
                    guard let done = try await group.next() else { break }
                    inflight -= 1
                    total += Int64(done)
                    progress?(total)
                    try Task.checkCancellation()
                }
            }
            try await closeHandle(handle)
            return total
        } catch {
            try? await closeHandle(handle)
            throw error
        }
    }
}
