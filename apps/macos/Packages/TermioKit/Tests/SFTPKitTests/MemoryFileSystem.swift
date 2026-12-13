import Foundation
@testable import SFTPKit
import Synchronization

/// In-memory `FileBrowsing` for BrowserModel tests. Paths are absolute and normalized.
final class MemoryFileSystem: FileBrowsing {
    struct Node {
        var kind: FileEntry.Kind
        var mode: UInt32
        var size: UInt64 = 0
        var modified = Date(timeIntervalSince1970: 0)
    }

    let isRemote: Bool
    let home: String
    private let nodes: Mutex<[String: Node]>
    /// Every mutating call, e.g. `rename /a /b`, for assertions.
    let log = Mutex<[String]>([])

    init(isRemote: Bool = true, home: String = "/home/user") {
        self.isRemote = isRemote
        self.home = home
        var initial: [String: Node] = ["/": Node(kind: .directory, mode: FileMode.directory | 0o755)]
        var current = ""
        for part in home.split(separator: "/") {
            current += "/" + part
            initial[current] = Node(kind: .directory, mode: FileMode.directory | 0o755)
        }
        nodes = Mutex(initial)
    }

    func addDirectory(_ path: String, modified: TimeInterval = 0) {
        nodes.withLock { $0[path] = Node(kind: .directory, mode: FileMode.directory | 0o755, modified: Date(timeIntervalSince1970: modified)) }
    }

    func addFile(_ path: String, size: UInt64 = 0, modified: TimeInterval = 0, mode: UInt32 = 0o644) {
        nodes.withLock {
            $0[path] = Node(kind: .file, mode: FileMode.regular | mode, size: size, modified: Date(timeIntervalSince1970: modified))
        }
    }

    func exists(_ path: String) -> Bool { nodes.withLock { $0[path] != nil } }
    func mode(_ path: String) -> UInt32? { nodes.withLock { $0[path]?.mode } }

    // MARK: - FileBrowsing

    func homeDirectory() async throws -> String { home }

    func canonicalize(_ path: String) async throws -> String {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed == "~" { return home }
        if trimmed.hasPrefix("~/") { return RemotePath.normalize(RemotePath.join(home, String(trimmed.dropFirst(2)))) }
        return RemotePath.normalize(trimmed.hasPrefix("/") ? trimmed : RemotePath.join(home, trimmed))
    }

    func list(_ path: String) async throws -> [FileEntry] {
        try nodes.withLock { all in
            guard let dir = all[path] else { throw SFTPError.noSuchFile(path) }
            guard dir.kind == .directory else { throw SFTPError.failure("not a directory") }
            return all.compactMap { key, node in
                guard key != "/", RemotePath.parent(key) == path else { return nil }
                return Self.entry(key, node)
            }
        }
    }

    func entry(at path: String) async throws -> FileEntry {
        try nodes.withLock { all in
            guard let node = all[path] else { throw SFTPError.noSuchFile(path) }
            return Self.entry(path, node)
        }
    }

    func makeDirectory(_ path: String) async throws {
        try nodes.withLock { all in
            guard all[path] == nil else { throw SFTPError.failure("exists") }
            all[path] = Node(kind: .directory, mode: FileMode.directory | 0o755)
        }
        log.withLock { $0.append("mkdir \(path)") }
    }

    func rename(_ from: String, to: String) async throws {
        try nodes.withLock { all in
            guard all[from] != nil else { throw SFTPError.noSuchFile(from) }
            guard all[to] == nil else { throw SFTPError.failure("exists") }
            for key in all.keys where key == from || key.hasPrefix(from + "/") {
                all[to + key.dropFirst(from.count)] = all.removeValue(forKey: key)
            }
        }
        log.withLock { $0.append("rename \(from) \(to)") }
    }

    func remove(_ entry: FileEntry) async throws {
        try nodes.withLock { all in
            guard all[entry.path] != nil else { throw SFTPError.noSuchFile(entry.path) }
            for key in all.keys where key == entry.path || key.hasPrefix(entry.path + "/") {
                all.removeValue(forKey: key)
            }
        }
        log.withLock { $0.append("remove \(entry.path)") }
    }

    func setPermissions(_ path: String, mode: UInt32) async throws {
        try nodes.withLock { all in
            guard var node = all[path] else { throw SFTPError.noSuchFile(path) }
            node.mode = (node.mode & FileMode.typeMask) | (mode & 0o7777)
            all[path] = node
        }
        log.withLock { $0.append("chmod \(path) \(String(mode, radix: 8))") }
    }

    private static func entry(_ path: String, _ node: Node) -> FileEntry {
        FileEntry(
            name: RemotePath.lastComponent(path), path: path, kind: node.kind, size: node.size,
            modified: node.modified, mode: node.mode
        )
    }
}

/// Records enqueued transfers instead of running them.
actor TransferRecorder: TransferEnqueuing {
    private(set) var requests: [TransferRequest] = []

    @discardableResult
    func enqueue(_ request: TransferRequest) async -> TransferID {
        requests.append(request)
        return UUID()
    }
}
