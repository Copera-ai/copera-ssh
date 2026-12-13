import Darwin
import Foundation

/// The local pane: the Mac's file system through `lstat`, `readlink` and `FileManager`.
public struct LocalFileSystem: FileBrowsing {
    public var isRemote: Bool { false }

    /// Directory that `~` and relative paths resolve against. Defaults to the user's home.
    public let home: String

    public init(home: String = NSHomeDirectory()) {
        self.home = home
    }

    public func homeDirectory() async throws -> String { home }

    public func canonicalize(_ path: String) async throws -> String {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        var expanded: String
        if trimmed.isEmpty || trimmed == "~" {
            expanded = home
        } else if trimmed.hasPrefix("~/") {
            expanded = RemotePath.join(home, String(trimmed.dropFirst(2)))
        } else if trimmed.hasPrefix("/") {
            expanded = trimmed
        } else {
            expanded = RemotePath.join(home, trimmed)
        }
        expanded = RemotePath.normalize(expanded)
        return expanded
    }

    public func list(_ path: String) async throws -> [FileEntry] {
        var entries: [FileEntry] = []
        for name in try Self.childNames(path) {
            // An entry may vanish between readdir and lstat; skip it instead of failing the listing.
            if let entry = try? Self.makeEntry(name: name, path: RemotePath.join(path, name)) {
                entries.append(entry)
            }
        }
        return entries
    }

    public func entry(at path: String) async throws -> FileEntry {
        try Self.makeEntry(name: RemotePath.lastComponent(path), path: path)
    }

    public func makeDirectory(_ path: String) async throws {
        guard mkdir(path, 0o755) == 0 else { throw Self.mapError("mkdir \(path)") }
    }

    public func rename(_ from: String, to: String) async throws {
        var st = stat()
        if lstat(to, &st) == 0 { throw SFTPError.failure("\(RemotePath.lastComponent(to)) already exists") }
        guard Darwin.rename(from, to) == 0 else { throw Self.mapError("rename \(from)") }
    }

    public func remove(_ entry: FileEntry) async throws {
        try Self.removeItem(entry.path)
    }

    public func setPermissions(_ path: String, mode: UInt32) async throws {
        guard chmod(path, mode_t(mode & 0o7777)) == 0 else { throw Self.mapError("chmod \(path)") }
    }

    // MARK: - Helpers

    static func makeEntry(name: String, path: String) throws -> FileEntry {
        var st = stat()
        guard lstat(path, &st) == 0 else { throw mapError("lstat \(path)") }
        let mode = UInt32(st.st_mode)
        let kind = FileEntry.kind(forMode: mode)
        var target: String?
        var targetIsDirectory = false
        if kind == .symlink {
            target = readLink(path)
            var resolved = stat()
            if fstatat(AT_FDCWD, path, &resolved, 0) == 0 { // follows the link
                targetIsDirectory = UInt32(resolved.st_mode) & FileMode.typeMask == FileMode.directory
            }
        }
        let mtime = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)
            + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000)
        return FileEntry(
            name: name, path: path, kind: kind, size: UInt64(max(st.st_size, 0)), modified: mtime,
            mode: mode, uid: st.st_uid, gid: st.st_gid,
            symlinkTarget: target, targetIsDirectory: targetIsDirectory
        )
    }

    static func readLink(_ path: String) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: path)
    }

    /// Names in a directory, without `.` and `..`.
    static func childNames(_ path: String) throws -> [String] {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: path)
        } catch let error as NSError {
            let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError
            let code = underlying?.domain == NSPOSIXErrorDomain ? Int32(underlying?.code ?? 0) : Self.posixCode(error)
            throw mapError("opendir \(path)", code)
        }
    }

    private static func posixCode(_ error: NSError) -> Int32 {
        switch error.code {
        case NSFileReadNoSuchFileError: ENOENT
        case NSFileReadNoPermissionError: EACCES
        default: EIO
        }
    }

    /// Recursive delete that never follows symlinks.
    static func removeItem(_ path: String) throws {
        var st = stat()
        guard lstat(path, &st) == 0 else { throw mapError("lstat \(path)") }
        if UInt32(st.st_mode) & FileMode.typeMask == FileMode.directory {
            for name in try childNames(path) { try removeItem(RemotePath.join(path, name)) }
            guard rmdir(path) == 0 else { throw mapError("rmdir \(path)") }
        } else {
            guard unlink(path) == 0 else { throw mapError("unlink \(path)") }
        }
    }

    static func mapError(_ operation: String, _ code: Int32 = errno) -> SFTPError {
        switch code {
        case ENOENT, ENOTDIR: .noSuchFile(operation)
        case EACCES, EPERM: .permissionDenied(operation)
        case EEXIST, ENOTEMPTY: .failure("\(operation): \(String(cString: strerror(code)))")
        default: .local(operation: operation, errno: code)
        }
    }
}
