import Foundation

/// The remote pane: `FileBrowsing` over an `SFTPClient`.
public struct RemoteFileSystem: FileBrowsing {
    public let client: SFTPClient

    public init(client: SFTPClient) {
        self.client = client
    }

    public var isRemote: Bool { true }

    public func homeDirectory() async throws -> String {
        try await client.homeDirectory()
    }

    /// `~` and `~/x` expand against the home directory; REALPATH resolves the rest server-side.
    public func canonicalize(_ path: String) async throws -> String {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        var expanded = trimmed.isEmpty ? "." : trimmed
        if expanded == "~" || expanded.hasPrefix("~/") {
            expanded = try await homeDirectory() + expanded.dropFirst()
        }
        return try await client.realpath(expanded)
    }

    public func list(_ path: String) async throws -> [FileEntry] {
        var entries = try await client.listUnmasked(path).map {
            Self.entry(name: $0.name, path: RemotePath.join(path, $0.name), attributes: $0.attributes)
        }
        // Symlinks: resolve target and whether it is a directory, concurrently (usually few).
        let links = entries.indices.filter { entries[$0].kind == .symlink }
        guard !links.isEmpty else { return entries }
        let client = client
        let resolved = await withTaskGroup(of: (Int, String?, Bool).self) { group in
            for index in links {
                let linkPath = entries[index].path
                group.addTask {
                    let target = try? await client.readlink(linkPath)
                    let isDirectory = (try? await client.stat(linkPath))?.isDirectory ?? false
                    return (index, target, isDirectory)
                }
            }
            var out: [(Int, String?, Bool)] = []
            for await item in group { out.append(item) }
            return out
        }
        for (index, target, isDirectory) in resolved {
            entries[index].symlinkTarget = target
            entries[index].targetIsDirectory = isDirectory
        }
        return entries
    }

    public func entry(at path: String) async throws -> FileEntry {
        var entry = Self.entry(name: RemotePath.lastComponent(path), path: path, attributes: try await client.unmasked(client.lstat(path), at: path))
        if entry.kind == .symlink {
            entry.symlinkTarget = try? await client.readlink(path)
            entry.targetIsDirectory = (try? await client.stat(path))?.isDirectory ?? false
        }
        return entry
    }

    public func makeDirectory(_ path: String) async throws {
        try await client.mkdir(path)
    }

    public func rename(_ from: String, to: String) async throws {
        // Plain v3 RENAME refuses an existing target, which is what a pane rename wants.
        try await client.rename(from, to: to)
    }

    public func remove(_ entry: FileEntry) async throws {
        try await Self.removeTree(entry.path, kind: entry.kind, client: client)
    }

    public func setPermissions(_ path: String, mode: UInt32) async throws {
        try await client.chmod(path, mode: mode)
    }

    /// Removes the folder itself first: that takes an empty one, and of a link that looks like a folder
    /// only the link. Goes in only when the server says that something is inside, never after another
    /// refusal: it could be about such a link, and what it leads to would be emptied.
    static func removeTree(_ path: String, kind: FileEntry.Kind, client: SFTPClient) async throws {
        guard kind == .directory else { return try await removeLeaf(path, isLink: kind == .symlink, client: client) }
        do {
            return try await client.rmdir(path)
        } catch let error as SFTPError where error.meansNotEmpty {}
        let name = RemotePath.lastComponent(path)
        // Someone could have put a link in its place.
        guard try await client.lstat(path).isDirectory else {
            throw SFTPError.failure("\u{201C}\(name)\u{201D} changed while it was being deleted")
        }
        if try await client.isJunction(path) {
            throw SFTPError.failure("\u{201C}\(name)\u{201D} leads to another folder and could not be deleted")
        }
        for child in try await client.listEntries(path) {
            try Task.checkCancellation()
            try await removeTree(RemotePath.join(path, child.name), kind: child.attributes.kind, client: client)
        }
        try await client.rmdir(path)
    }

    private static func removeLeaf(_ path: String, isLink: Bool, client: SFTPClient) async throws {
        do {
            try await client.remove(path)
        } catch let error as SFTPError where isLink && !error.isConnectionLoss {
            // On Windows a link to a folder is removed like a folder. It is the link that goes.
            guard try await client.isWindowsServer(path) else { throw error }
            try await client.rmdir(path)
        }
    }

    static func entry(name: String, path: String, attributes: SFTPAttributes) -> FileEntry {
        FileEntry(
            name: name, path: path, kind: attributes.kind, size: attributes.size ?? 0,
            modified: attributes.modified, mode: attributes.permissions ?? 0,
            uid: attributes.uid, gid: attributes.gid
        )
    }
}
