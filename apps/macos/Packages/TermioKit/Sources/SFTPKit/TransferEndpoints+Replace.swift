import Darwin
import Foundation

/// What must not be lost when something is overwritten.
///
/// A copy that replaces something is written beside it under a hidden name and takes its place only
/// once it is complete. Where a new file could not stand in for the old one (another owner, a folder
/// that takes no new files, a server that cannot rename over a file), the old file is written over
/// directly, and stopping that loses it: `keepsOldFile` tells before the user is asked.
extension TransferEndpoints {
    // MARK: One file on both sides

    /// Fails when the destination is the very file that would be read: writing would empty it. Only
    /// asked before writing over the file itself; a replacement beside it does it no harm.
    func refuseSameFile(_ sourcePath: String, _ destinationPath: String) async throws {
        guard try await isSameFile(sourcePath, destinationPath) else { return }
        let name = RemotePath.lastComponent(destinationPath)
        throw SFTPError.failure("\u{201C}\(name)\u{201D} is the same file on both sides, so it was not overwritten")
    }

    /// One server can be open in both panes, under two names, or show a file through links and mounts,
    /// and it can be this Mac, so neither the connection nor the path tells. Files that are one have the
    /// same size and time. Two that merely look alike are told apart by changing the time of the one
    /// about to be overwritten, for a moment, and looking at the other. In doubt they are the same.
    private func isSameFile(_ sourcePath: String, _ destinationPath: String) async throws -> Bool {
        if case .local = source, case .local = destination { return Self.isSameLocalFile(sourcePath, destinationPath) }
        guard let before = try await destinationNode(destinationPath), before.kind == .file else { return false }
        let theirs = try await sourceNode(sourcePath)
        // Looked at again, since a file that is being written changes between two looks.
        guard let after = try await destinationNode(destinationPath) else { return false }
        if Self.lookAlike(before, after), !Self.lookAlike(before, theirs) { return false }
        // One test at a time: two of them could take the other's mark for their own.
        let lock = "same file test"
        try await NamedLock.shared.acquire(lock)
        defer { NamedLock.shared.release(lock) }
        guard let current = try await destinationNode(destinationPath), let time = current.mtime else { return true }
        // As little as every file system can tell, so that a test cut short does little harm.
        let mark = time >= 2 ? time - 2 : time + 2
        guard try await setTime(destinationPath, mark, access: current.atime) else { return true }
        do {
            let isShared = try await isMarkShared(mark, sourcePath, destinationPath)
            try await restoreTime(destinationPath, time, access: current.atime)
            return isShared
        } catch {
            try? await restoreTime(destinationPath, time, access: current.atime)
            throw error
        }
    }

    /// It counts only when the destination had the mark before and after the look at the source.
    private func isMarkShared(_ mark: UInt32, _ sourcePath: String, _ destinationPath: String) async throws -> Bool {
        for _ in 0..<3 {
            let isMarked = try await destinationNode(destinationPath)?.mtime == mark
            let isShared = try await sourceNode(sourcePath).mtime == mark
            let isStillMarked = try await destinationNode(destinationPath)?.mtime == mark
            if isMarked, isStillMarked { return isShared }
        }
        return true
    }

    static func isSameLocalFile(_ sourcePath: String, _ destinationPath: String) -> Bool {
        var (one, two) = (Darwin.stat(), Darwin.stat())
        guard stat(sourcePath, &one) == 0, lstat(destinationPath, &two) == 0 else { return false }
        return one.st_dev == two.st_dev && one.st_ino == two.st_ino
    }

    /// What the files written over directly are locked by, on whatever server they are: one server can
    /// have several connections and names, and this Mac can be one.
    func lockName(of path: String) async -> String {
        let real: String? = switch destination {
        case let .remote(client): try? await client.realpath(path)
        case .local: URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        }
        return "path " + (real ?? RemotePath.normalize(path)).lowercased()
    }

    private static func lookAlike(_ one: TransferNode, _ two: TransferNode) -> Bool {
        one.size == two.size && one.mtime == two.mtime
    }

    /// False when the file's time may not be changed.
    private func setTime(_ path: String, _ time: UInt32, access: UInt32?) async throws -> Bool {
        do {
            let node = TransferNode(kind: .file, size: 0, mode: 0, mtime: time, atime: access)
            try await applyAttributes(path, from: node, permissions: false, times: true)
            return true
        } catch let error as SFTPError where !error.isConnectionLoss {
            return false
        }
    }

    /// Also when the transfer was stopped meanwhile.
    private func restoreTime(_ path: String, _ time: UInt32, access: UInt32?) async throws {
        _ = try await Task { try await setTime(path, time, access: access) }.value
    }

    // MARK: A file over a file

    /// Whether overwriting leaves the old file as it was until the copy is complete. For a folder:
    /// whether that is so in general for the files in it.
    func keepsOldFile(_ path: String, _ existing: TransferNode) async throws -> Bool {
        if existing.kind == .directory {
            guard case let .remote(client) = destination else { return true }
            return try await client.canReplaceByRename(path)
        }
        guard let partial = try await makeReplacement(for: path, source: nil) else { return false }
        await removeQuietly(partial)
        return true
    }

    /// An empty file beside the one at `path`, with its owner, group and permissions, to write to and
    /// then move over it. nil when that would not be the same as writing to the old one.
    func makeReplacement(for path: String, source: TransferNode?) async throws -> String? {
        let partial = Self.hiddenPath(beside: path, "part")
        // A file only its owner may read is never readable by others, not even while it is copied.
        let secret = source.flatMap { !$0.hasNoType && $0.mode & 0o044 == 0 ? $0.mode & 0o777 | 0o200 : nil }
        switch destination {
        case .local:
            return Self.makeLocalReplacement(for: path, at: partial, mode: secret) ? partial : nil
        case let .remote(client):
            guard try await client.canReplaceByRename(path) else { return nil }
            var isCreated = false
            do {
                let old = try await client.lstat(path)
                guard old.kind == .file, old.uid != nil, old.gid != nil else { return nil }
                // A file the user may not write stays protected, although its folder would allow replacing it.
                try await client.close(client.open(path, flags: .write))
                let handle = try await client.open(
                    partial, flags: [.write, .create, .exclusive], attributes: SFTPAttributes(permissions: 0o600)
                )
                isCreated = true
                try await client.close(handle)
                let mode = secret ?? (old.permissions ?? 0) & 0o777
                if try await client.takeIdentity(partial, of: old, mode: mode) { return partial }
            } catch let error as SFTPError where !error.isConnectionLoss {
                // Not possible here. Writing to the file itself works, or fails with the reason to show.
            } catch {
                if isCreated { await removeQuietly(partial) }
                throw error
            }
            if isCreated { await removeQuietly(partial) }
            return nil
        }
    }

    private static func makeLocalReplacement(for path: String, at partial: String, mode: UInt32?) -> Bool {
        var (old, new) = (Darwin.stat(), Darwin.stat())
        let current = open(path, O_WRONLY | O_CLOEXEC | O_NOFOLLOW)
        guard current >= 0 else { return false }
        defer { close(current) }
        guard fstat(current, &old) == 0, UInt32(old.st_mode) & FileMode.typeMask == FileMode.regular else { return false }
        let file = open(partial, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard file >= 0 else { return false }
        defer { close(file) }
        let wanted = mode.map { mode_t($0) } ?? old.st_mode & 0o777
        let isLike = fstat(file, &new) == 0
            && ((new.st_uid, new.st_gid) == (old.st_uid, old.st_gid) || fchown(file, old.st_uid, old.st_gid) == 0)
            && copyfile(path, partial, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR)) == 0
            && fchmod(file, wanted) == 0
        if !isLike { unlink(partial) }
        return isLike
    }

    /// Puts a complete copy in the place of the old file, in one step. Not cancelled: nobody would
    /// know which of the two is there.
    func moveOver(_ partial: String, _ path: String) async throws {
        switch destination {
        case let .remote(client): try await Task { try await client.posixRename(partial, to: path) }.value
        case .local: guard Darwin.rename(partial, path) == 0 else { throw SFTPError.localError("rename \(path)") }
        }
    }

    // MARK: Anything else that must make way

    /// Puts a complete copy where something of another kind is: that one steps aside, the copy takes
    /// its name, and only then the old one is deleted.
    func swap(_ partial: String, into path: String, replacing kind: FileEntry.Kind) async throws {
        try await Task {
            let aside = Self.hiddenPath(beside: path, "old")
            let name = RemotePath.lastComponent(path)
            guard try await destinationNode(path)?.kind == kind else { throw SFTPError.destinationExists(path) }
            try await rename(path, to: aside)
            do {
                try await rename(partial, to: path)
            } catch {
                do {
                    try await rename(aside, to: path)
                } catch {
                    throw SFTPError.failure("\u{201C}\(name)\u{201D} could not be replaced. The old one is now called \(RemotePath.lastComponent(aside))")
                }
                throw error
            }
            do {
                try await removeDestination(aside, kind: kind)
            } catch {
                throw SFTPError.failure(
                    "The copy is complete, but the old \u{201C}\(name)\u{201D} could not be deleted. It is now called \(RemotePath.lastComponent(aside))"
                )
            }
        }.value
    }

    private func rename(_ from: String, to: String) async throws {
        switch destination {
        case let .remote(client): try await client.rename(from, to: to)
        case .local: try await LocalFileSystem().rename(from, to: to)
        }
    }

    /// Removes what is left of a copy, ignoring errors (and the task's cancellation).
    func removeQuietly(_ path: String) async {
        await Task {
            guard let left = try? await destinationNode(path) else { return }
            try? await removeDestination(path, kind: left.kind)
        }.value
    }

    static func hiddenPath(beside path: String, _ suffix: String) -> String {
        RemotePath.join(RemotePath.parent(path), ".\(UUID().uuidString.lowercased()).\(suffix)")
    }
}

extension SFTPClient {
    /// Plain SFTP refuses to rename over a file; an extension does it in one step. Never on Windows:
    /// who may read a file is in its access list there, which SFTP does not show, so a private file
    /// would be replaced by one with the rights of its folder.
    func canReplaceByRename(_ path: String) async throws -> Bool {
        if let replacesByRename { return replacesByRename }
        guard hasExtension("posix-rename@openssh.com") else { return false }
        let answer = try await !isWindowsServer(path)
        replacesByRename = answer
        return answer
    }

    /// Gives a new file the owner, group and permissions of an old one, and checks that it has them:
    /// some servers accept a change and ignore it.
    fileprivate nonisolated func takeIdentity(_ path: String, of old: SFTPAttributes, mode: UInt32) async throws -> Bool {
        let new = try await lstat(path)
        if (new.uid, new.gid) != (old.uid, old.gid) {
            try await setstat(path, SFTPAttributes(uid: old.uid, gid: old.gid))
        }
        try await chmod(path, mode: mode)
        let now = try await lstat(path)
        return (now.uid, now.gid) == (old.uid, old.gid) && (now.permissions ?? 0) & 0o777 == mode
    }
}
