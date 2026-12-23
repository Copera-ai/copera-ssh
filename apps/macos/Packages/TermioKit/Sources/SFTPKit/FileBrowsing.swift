import Foundation

/// The operations a pane needs, implemented by `LocalFileSystem` and `RemoteFileSystem`.
public protocol FileBrowsing: Sendable {
    /// True for the SFTP side. Decides upload vs download for "Copy to target directory".
    var isRemote: Bool { get }
    /// The directory a pane opens in (home on both sides).
    func homeDirectory() async throws -> String
    /// Absolute, normalized form of `path` (expands `~`, resolves `.` and `..`).
    func canonicalize(_ path: String) async throws -> String
    /// Every entry of a directory except `.` and `..`, unsorted.
    func list(_ path: String) async throws -> [FileEntry]
    /// The entry at `path` (does not follow a final symlink).
    func entry(at path: String) async throws -> FileEntry
    func makeDirectory(_ path: String) async throws
    /// Renames or moves. Fails when the destination exists.
    func rename(_ from: String, to: String) async throws
    /// Removes a file, a symlink, or a directory with everything in it.
    func remove(_ entry: FileEntry) async throws
    /// chmod: permission bits only (0o7777).
    func setPermissions(_ path: String, mode: UInt32) async throws
}

/// POSIX path helpers (remote paths are always `/`-separated strings).
public enum RemotePath {
    public static func join(_ directory: String, _ name: String) -> String {
        if directory.isEmpty { return name }
        return directory.hasSuffix("/") ? directory + name : directory + "/" + name
    }

    public static func lastComponent(_ path: String) -> String {
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        guard let slash = trimmed.lastIndex(of: "/") else { return trimmed }
        let name = String(trimmed[trimmed.index(after: slash)...])
        return name.isEmpty ? "/" : name
    }

    /// Whether a name from a listing stays inside its directory.
    static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    /// Parent directory; `/` for `/` and for top-level entries.
    public static func parent(_ path: String) -> String {
        let normalized = normalize(path)
        guard normalized != "/", let slash = normalized.lastIndex(of: "/") else { return "/" }
        return slash == normalized.startIndex ? "/" : String(normalized[..<slash])
    }

    /// Collapses `//`, `.` and `..` lexically. Relative paths stay relative.
    public static func normalize(_ path: String) -> String {
        let absolute = path.hasPrefix("/")
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..":
                if let last = parts.last, last != ".." {
                    parts.removeLast()
                } else if !absolute {
                    parts.append(part)
                }
            default: parts.append(part)
            }
        }
        let joined = parts.joined(separator: "/")
        if absolute { return "/" + joined }
        return joined.isEmpty ? "." : joined
    }

    /// Breadcrumb components: `/a/b` → [("/", "/"), ("a", "/a"), ("b", "/a/b")].
    public static func components(_ path: String) -> [(name: String, path: String)] {
        let normalized = normalize(path)
        guard normalized.hasPrefix("/") else { return [(normalized, normalized)] }
        var result: [(name: String, path: String)] = [("/", "/")]
        var current = ""
        for part in normalized.split(separator: "/") {
            current += "/" + part
            result.append((String(part), current))
        }
        return result
    }

    /// `name.ext` → `name 2.ext`, `name 3.ext`… (Finder style) until `exists` says no.
    public static func uniqueName(_ name: String, exists: (String) async throws -> Bool) async rethrows -> String {
        let (base, ext) = splitExtension(name)
        var counter = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            if try await !exists(candidate) { return candidate }
            counter += 1
        }
    }

    static func splitExtension(_ name: String) -> (String, String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        return (String(name[..<dot]), String(name[name.index(after: dot)...]))
    }
}
