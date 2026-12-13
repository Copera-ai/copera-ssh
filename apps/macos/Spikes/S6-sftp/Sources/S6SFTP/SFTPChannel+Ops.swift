import Foundation

extension SFTPChannel {
    nonisolated func realpath(_ path: String) async throws -> String {
        var r = try expect(await send(pathRequest(FXP.realpath, path)), FXP.name)
        guard try r.u32() >= 1 else { throw SFTPError.badMessage("empty NAME") }
        return try r.string()
    }

    nonisolated func stat(_ path: String) async throws -> FileAttributes {
        var r = try expect(await send(pathRequest(FXP.stat, path)), FXP.attrs)
        return try r.attrs()
    }

    nonisolated func lstat(_ path: String) async throws -> FileAttributes {
        var r = try expect(await send(pathRequest(FXP.lstat, path)), FXP.attrs)
        return try r.attrs()
    }

    nonisolated func fstat(_ handle: [UInt8]) async throws -> FileAttributes {
        var r = try expect(await send(handleRequest(FXP.fstat, handle)), FXP.attrs)
        return try r.attrs()
    }

    nonisolated func open(_ path: String, flags: OpenFlags, attrs: FileAttributes = .init()) async throws -> [UInt8] {
        var w = PacketWriter(type: FXP.open)
        w.string(path)
        w.u32(flags.rawValue)
        w.attrs(attrs)
        var r = try expect(await send(w.finish()), FXP.handle)
        return Array(try r.bytes())
    }

    nonisolated func closeHandle(_ handle: [UInt8]) async throws {
        try checkStatus(await send(handleRequest(FXP.close, handle)))
    }

    /// Returns nil on EOF. The slice aliases the reply buffer (no copy).
    nonisolated func read(_ handle: [UInt8], offset: UInt64, length: Int) async throws -> ArraySlice<UInt8>? {
        var w = PacketWriter(type: FXP.read)
        w.string(handle)
        w.u64(offset)
        w.u32(UInt32(length))
        let p = try await send(w.finish())
        if p.type == FXP.status {
            var r = ByteReader(p.payload, at: 4)
            if try r.u32() == 1 { return nil } // SSH_FX_EOF
            try checkStatus(p)
        }
        var r = try expect(p, FXP.data)
        return try r.bytes()
    }

    nonisolated func write(_ handle: [UInt8], offset: UInt64, data: some Collection<UInt8>) async throws {
        var w = PacketWriter(type: FXP.write, capacity: handle.count + data.count + 16)
        w.string(handle)
        w.u64(offset)
        w.string(data)
        try checkStatus(await send(w.finish()))
    }

    nonisolated func opendir(_ path: String) async throws -> [UInt8] {
        var r = try expect(await send(pathRequest(FXP.opendir, path)), FXP.handle)
        return Array(try r.bytes())
    }

    /// One READDIR batch; nil at EOF.
    nonisolated func readdir(_ handle: [UInt8]) async throws -> [DirEntry]? {
        let p = try await send(handleRequest(FXP.readdir, handle))
        if p.type == FXP.status {
            var r = ByteReader(p.payload, at: 4)
            if try r.u32() == 1 { return nil }
            try checkStatus(p)
        }
        var r = try expect(p, FXP.name)
        return try (0 ..< r.u32()).map { _ in DirEntry(name: try r.string(), longname: try r.string(), attrs: try r.attrs()) }
    }

    nonisolated func list(_ path: String) async throws -> [DirEntry] {
        let h = try await opendir(path)
        var all: [DirEntry] = []
        do {
            while let batch = try await readdir(h) { all += batch }
        } catch {
            try? await closeHandle(h)
            throw error
        }
        try await closeHandle(h)
        return all
    }

    nonisolated func mkdir(_ path: String, permissions: UInt32 = 0o755) async throws {
        var w = PacketWriter(type: FXP.mkdir)
        w.string(path)
        w.attrs(FileAttributes(permissions: permissions))
        try checkStatus(await send(w.finish()))
    }

    nonisolated func rmdir(_ path: String) async throws { try checkStatus(await send(pathRequest(FXP.rmdir, path))) }
    nonisolated func remove(_ path: String) async throws { try checkStatus(await send(pathRequest(FXP.remove, path))) }

    /// v3 RENAME: OpenSSH implements it with link()+unlink(), so it FAILS if `to` exists.
    nonisolated func rename(_ from: String, to: String) async throws {
        var w = PacketWriter(type: FXP.rename)
        w.string(from)
        w.string(to)
        try checkStatus(await send(w.finish()))
    }

    /// posix-rename@openssh.com: rename(2) semantics, atomically replaces `to`.
    nonisolated func posixRename(_ from: String, to: String) async throws {
        try checkStatus(await send(extendedRequest("posix-rename@openssh.com") { $0.string(from); $0.string(to) }))
    }

    nonisolated func setstat(_ path: String, _ attrs: FileAttributes) async throws {
        var w = PacketWriter(type: FXP.setstat)
        w.string(path)
        w.attrs(attrs)
        try checkStatus(await send(w.finish()))
    }

    nonisolated func chmod(_ path: String, _ mode: UInt32) async throws {
        try await setstat(path, FileAttributes(permissions: mode))
    }

    /// OpenSSH pitfall: its sftp-server reads SYMLINK args as (targetpath, linkpath), reversed vs the draft.
    nonisolated func symlinkOpenSSH(target: String, link: String) async throws {
        var w = PacketWriter(type: FXP.symlink)
        w.string(target)
        w.string(link)
        try checkStatus(await send(w.finish()))
    }

    nonisolated func readlink(_ path: String) async throws -> String {
        var r = try expect(await send(pathRequest(FXP.readlink, path)), FXP.name)
        _ = try r.u32()
        return try r.string()
    }

    // MARK: extensions

    nonisolated func fetchLimits() async throws -> SFTPLimits {
        var r = try expect(await send(extendedRequest("limits@openssh.com")), FXP.extendedReply)
        return SFTPLimits(maxPacket: try r.u64(), maxRead: try r.u64(), maxWrite: try r.u64(), maxOpenHandles: try r.u64())
    }

    nonisolated func statvfs(_ path: String) async throws -> StatVFS {
        var r = try expect(await send(extendedRequest("statvfs@openssh.com") { $0.string(path) }), FXP.extendedReply)
        let v = try (0 ..< 11).map { _ in try r.u64() }
        return StatVFS(bsize: v[0], frsize: v[1], blocks: v[2], bfree: v[3], bavail: v[4], files: v[5],
                       ffree: v[6], favail: v[7], fsid: v[8], flag: v[9], namemax: v[10])
    }

    /// home-directory extension: expands "" or "~user" style names server-side.
    nonisolated func homeDirectory(_ user: String = "") async throws -> String {
        var r = try expect(await send(extendedRequest("home-directory") { $0.string(user) }), FXP.name)
        _ = try r.u32()
        return try r.string()
    }

    /// copy-data: server-side copy between two open handles (length 0 = to EOF).
    nonisolated func copyData(from src: [UInt8], to dst: [UInt8], length: UInt64 = 0) async throws {
        try checkStatus(await send(extendedRequest("copy-data") {
            $0.string(src); $0.u64(0); $0.u64(length); $0.string(dst); $0.u64(0)
        }))
    }
}
