import Foundation

/// An open file or directory handle (opaque bytes from the server).
public struct SFTPHandle: Sendable, Hashable {
    public let bytes: [UInt8]
}

extension SFTPClient {
    // MARK: paths and attributes

    public nonisolated func realpath(_ path: String) async throws -> String {
        var reader = try expect(await send(pathRequest(FXP.realpath, path)), FXP.name)
        guard try reader.u32() >= 1 else { throw SFTPError.badMessage("empty NAME") }
        return try reader.string()
    }

    /// Follows symlinks.
    public nonisolated func stat(_ path: String) async throws -> SFTPAttributes {
        var reader = try expect(await send(pathRequest(FXP.stat, path)), FXP.attrs)
        return try reader.attrs()
    }

    /// Does not follow a final symlink.
    public nonisolated func lstat(_ path: String) async throws -> SFTPAttributes {
        var reader = try expect(await send(pathRequest(FXP.lstat, path)), FXP.attrs)
        return try reader.attrs()
    }

    public nonisolated func fstat(_ handle: SFTPHandle) async throws -> SFTPAttributes {
        var reader = try expect(await send(handleRequest(FXP.fstat, handle.bytes)), FXP.attrs)
        return try reader.attrs()
    }

    /// nil when nothing exists at `path` (other errors still throw).
    public nonisolated func lstatIfExists(_ path: String) async throws -> SFTPAttributes? {
        do {
            return try await lstat(path)
        } catch SFTPError.noSuchFile {
            return nil
        }
    }

    public nonisolated func setstat(_ path: String, _ attrs: SFTPAttributes) async throws {
        var writer = PacketWriter(type: FXP.setstat)
        writer.string(path)
        writer.attrs(attrs)
        try checkStatus(await send(writer.finish()))
    }

    public nonisolated func fsetstat(_ handle: SFTPHandle, _ attrs: SFTPAttributes) async throws {
        var writer = PacketWriter(type: FXP.fsetstat)
        writer.string(handle.bytes)
        writer.attrs(attrs)
        try checkStatus(await send(writer.finish()))
    }

    /// chmod: permission bits (0o7777).
    public nonisolated func chmod(_ path: String, mode: UInt32) async throws {
        try await setstat(path, SFTPAttributes(permissions: mode & 0o7777))
    }

    // MARK: files

    public nonisolated func open(_ path: String, flags: SFTPOpenFlags, attributes: SFTPAttributes = .init()) async throws -> SFTPHandle {
        var writer = PacketWriter(type: FXP.open)
        writer.string(path)
        writer.u32(flags.rawValue)
        writer.attrs(attributes)
        var reader = try expect(await send(writer.finish()), FXP.handle)
        return SFTPHandle(bytes: Array(try reader.bytes()))
    }

    public nonisolated func close(_ handle: SFTPHandle) async throws {
        try checkStatus(await send(handleRequest(FXP.close, handle.bytes)))
    }

    /// One READ. nil at EOF; the result may be shorter than `length`.
    public nonisolated func read(_ handle: SFTPHandle, offset: UInt64, length: Int) async throws -> ArraySlice<UInt8>? {
        var writer = PacketWriter(type: FXP.read)
        writer.string(handle.bytes)
        writer.u64(offset)
        writer.u32(UInt32(length))
        let packet = try await send(writer.finish())
        if try isEOF(packet) { return nil }
        var reader = try expect(packet, FXP.data)
        return try reader.bytes()
    }

    /// One WRITE.
    public nonisolated func write(_ handle: SFTPHandle, offset: UInt64, data: some Collection<UInt8>) async throws {
        var writer = PacketWriter(type: FXP.write, capacity: handle.bytes.count + data.count + 16)
        writer.string(handle.bytes)
        writer.u64(offset)
        writer.string(data)
        try checkStatus(await send(writer.finish()))
    }

    // MARK: directories

    public nonisolated func opendir(_ path: String) async throws -> SFTPHandle {
        var reader = try expect(await send(pathRequest(FXP.opendir, path)), FXP.handle)
        return SFTPHandle(bytes: Array(try reader.bytes()))
    }

    /// One READDIR batch; nil at EOF.
    public nonisolated func readdir(_ handle: SFTPHandle) async throws -> [SFTPNameEntry]? {
        let packet = try await send(handleRequest(FXP.readdir, handle.bytes))
        if try isEOF(packet) { return nil }
        var reader = try expect(packet, FXP.name)
        let count = try reader.u32()
        // Each name takes at least 12 bytes.
        guard reader.remaining / 12 >= count else { throw SFTPError.badMessage("short NAME") }
        return try (0 ..< count).map { _ in
            SFTPNameEntry(name: try reader.string(), longname: try reader.string(), attributes: try reader.attrs())
        }
    }

    /// The whole directory (including `.` and `..` when the server sends them).
    public nonisolated func listDirectory(_ path: String) async throws -> [SFTPNameEntry] {
        let handle = try await opendir(path)
        var all: [SFTPNameEntry] = []
        do {
            while let batch = try await readdir(handle) { all += batch }
        } catch {
            try? await close(handle)
            throw error
        }
        try await close(handle)
        return all
    }

    /// What a directory holds, without `.` and `..`. The server chooses the names: one that is not a
    /// plain name could lead anywhere, so it is left out. Entries listed without a type are asked
    /// about one by one, which most servers answer.
    nonisolated func listEntries(_ path: String) async throws -> [SFTPNameEntry] {
        var entries = try await listDirectory(path).filter { RemotePath.isPlainName($0.name) }
        let unclear = entries.indices.filter { entries[$0].attributes.hasNoType }
        let listed = entries
        let answers = try await concurrently(unclear) { index in
            do {
                return try await self.lstat(RemotePath.join(path, listed[index].name))
            } catch let error as SFTPError where !error.isConnectionLoss {
                return listed[index].attributes // gone, or not for this user
            }
        }
        for (index, attributes) in zip(unclear, answers) { entries[index].attributes = attributes }
        return entries
    }

    public nonisolated func mkdir(_ path: String, mode: UInt32 = 0o755) async throws {
        var writer = PacketWriter(type: FXP.mkdir)
        writer.string(path)
        writer.attrs(SFTPAttributes(permissions: mode))
        try checkStatus(await send(writer.finish()))
    }

    public nonisolated func rmdir(_ path: String) async throws {
        try checkStatus(await send(pathRequest(FXP.rmdir, path)))
    }

    public nonisolated func remove(_ path: String) async throws {
        try checkStatus(await send(pathRequest(FXP.remove, path)))
    }

    // MARK: rename and links

    /// Plain v3 RENAME: OpenSSH implements it with link()+unlink(), so it fails if `to` exists.
    public nonisolated func rename(_ from: String, to: String) async throws {
        var writer = PacketWriter(type: FXP.rename)
        writer.string(from)
        writer.string(to)
        try checkStatus(await send(writer.finish()))
    }

    /// rename(2) semantics (atomically replaces `to`) via `posix-rename@openssh.com`; falls back to
    /// remove + RENAME when the extension is missing.
    public func posixRename(_ from: String, to: String) async throws {
        if hasExtension("posix-rename@openssh.com") {
            try checkStatus(await send(extendedRequest("posix-rename@openssh.com") { $0.string(from); $0.string(to) }))
        } else {
            try? await remove(to)
            try await rename(from, to: to)
        }
    }

    public nonisolated func readlink(_ path: String) async throws -> String {
        var reader = try expect(await send(pathRequest(FXP.readlink, path)), FXP.name)
        guard try reader.u32() >= 1 else { throw SFTPError.badMessage("empty NAME") }
        return try reader.string()
    }

    /// Creates `link` pointing at `target`. OpenSSH's sftp-server takes the arguments in the reverse
    /// of the draft's order; this method sends them the way OpenSSH expects.
    public nonisolated func symlink(target: String, link: String) async throws {
        var writer = PacketWriter(type: FXP.symlink)
        writer.string(target)
        writer.string(link)
        try checkStatus(await send(writer.finish()))
    }

    // MARK: extensions

    nonisolated func fetchLimits() async throws -> SFTPLimits {
        var reader = try expect(await send(extendedRequest("limits@openssh.com")), FXP.extendedReply)
        return SFTPLimits(maxPacket: try reader.u64(), maxRead: try reader.u64(), maxWrite: try reader.u64(), maxOpenHandles: try reader.u64())
    }

    /// Free space (`statvfs@openssh.com`).
    public func statvfs(_ path: String) async throws -> SFTPFileSystemStats {
        try requireExtension("statvfs@openssh.com")
        var reader = try expect(await send(extendedRequest("statvfs@openssh.com") { $0.string(path) }), FXP.extendedReply)
        let values = try (0 ..< 11).map { _ in try reader.u64() }
        return SFTPFileSystemStats(
            blockSize: values[0], fragmentSize: values[1], blocks: values[2], freeBlocks: values[3],
            availableBlocks: values[4], maxNameLength: values[10]
        )
    }

    /// The user's home directory (`home-directory` extension, else REALPATH of `.`).
    public func homeDirectory() async throws -> String {
        guard hasExtension("home-directory") else { return try await realpath(".") }
        var reader = try expect(await send(extendedRequest("home-directory") { $0.string("") }), FXP.name)
        guard try reader.u32() >= 1 else { throw SFTPError.badMessage("empty NAME") }
        return try reader.string()
    }

    /// Flushes an open file to disk (`fsync@openssh.com`). No-op when not offered.
    public func fsync(_ handle: SFTPHandle) async throws {
        guard hasExtension("fsync@openssh.com") else { return }
        try checkStatus(await send(extendedRequest("fsync@openssh.com") { $0.string(handle.bytes) }))
    }
}
