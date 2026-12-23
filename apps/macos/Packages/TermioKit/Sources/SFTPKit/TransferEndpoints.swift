import Darwin
import Foundation

/// What a transfer needs to know about one file or directory on either side.
struct TransferNode: Sendable, Equatable {
    var kind: FileEntry.Kind
    var size: UInt64
    var mode: UInt32
    var mtime: UInt32?
    var atime: UInt32?

    init(kind: FileEntry.Kind, size: UInt64, mode: UInt32, mtime: UInt32?, atime: UInt32? = nil) {
        self.kind = kind
        self.size = size
        self.mode = mode
        self.mtime = mtime
        self.atime = atime
    }

    init(_ attrs: SFTPAttributes) {
        self.init(kind: attrs.kind, size: attrs.size ?? 0, mode: attrs.permissions ?? 0, mtime: attrs.mtime, atime: attrs.atime)
    }

    init(_ info: Darwin.stat) {
        let mode = UInt32(info.st_mode)
        self.init(
            kind: FileEntry.kind(forMode: mode), size: UInt64(max(0, info.st_size)), mode: mode,
            mtime: UInt32(clamping: info.st_mtimespec.tv_sec), atime: UInt32(clamping: info.st_atimespec.tv_sec)
        )
    }

    /// The server did not say what this is.
    var hasNoType: Bool { mode & FileMode.typeMask == 0 }

    var modified: Date? { mtime.map { Date(timeIntervalSince1970: TimeInterval($0)) } }
}

/// The two sides of a transfer, so the job logic is written once for every direction
/// (local or remote source, local or remote destination, any pair of servers).
struct TransferEndpoints: Sendable {
    let source: TransferLocation
    let destination: TransferLocation

    // MARK: source side

    /// The top-level source, following a symlink.
    func sourceNode(_ path: String) async throws -> TransferNode {
        switch source {
        case let .remote(client): return TransferNode(try await client.stat(path))
        case .local: return try Self.localStat(path, follow: true) ?? { throw SFTPError.noSuchFile(path) }()
        }
    }

    /// Children of a source directory (lstat: symlinks are not followed).
    func sourceChildren(_ path: String) async throws -> [(name: String, node: TransferNode)] {
        if case let .remote(client) = source {
            return try await client.listUnmasked(path)
                .map { ($0.name, TransferNode($0.attributes)) }
        }
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: path)
        } catch {
            throw SFTPError.localError("list \(path)", Self.posixCode(error))
        }
        return try names.compactMap { name in
            try Self.localStat(RemotePath.join(path, name), follow: false).map { (name, $0) }
        }
    }

    // MARK: destination side

    func destinationNode(_ path: String) async throws -> TransferNode? {
        switch destination {
        case let .remote(client):
            if let found = try await client.lstatIfExists(path) { TransferNode(try await client.unmasked(found, at: path)) } else { nil }
        case .local: try Self.localStat(path, follow: false)
        }
    }

    /// Creates a directory; an existing directory is fine (merge). A link to one is not: following it
    /// would write outside the folder the user chose.
    func makeDestinationDirectory(_ path: String, mode: UInt32) async throws {
        if let existing = try await destinationNode(path) {
            guard existing.kind == .directory else { throw SFTPError.destinationExists(path) }
            return
        }
        switch destination {
        case let .remote(client):
            try await client.mkdir(path, mode: mode & 0o7777)
        case .local:
            guard Darwin.mkdir(path, mode_t(mode & 0o7777)) == 0 else { throw SFTPError.localError("mkdir \(path)") }
        }
    }

    func removeDestination(_ path: String, kind: FileEntry.Kind) async throws {
        switch destination {
        case let .remote(client):
            try await RemoteFileSystem.removeTree(path, kind: kind, client: client)
        case .local:
            do {
                try FileManager.default.removeItem(atPath: path)
            } catch {
                throw SFTPError.localError("remove \(path)", Self.posixCode(error))
            }
        }
    }

    /// Removes a half-written file, ignoring errors (and the task's cancellation).
    func removePartial(_ path: String) async {
        switch destination {
        case let .remote(client): await Task { try? await client.remove(path) }.value
        case .local: unlink(path)
        }
    }

    func copyFile( // swiftlint:disable:this function_parameter_count
        from sourcePath: String, to destinationPath: String, isNew: Bool, node: TransferNode, tuning: SFTPTransferTuning,
        onOpen: @escaping @Sendable () -> Void, progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let mode = node.mode & 0o777 == 0 ? 0o644 : node.mode & 0o777
        switch (source, destination) {
        case let (.remote(client), .local):
            try await client.download(sourcePath, to: destinationPath, isNew: isNew, tuning: tuning, onOpen: onOpen, progress: progress)
        case let (.local, .remote(client)):
            try await client.upload(sourcePath, to: destinationPath, mode: mode, isNew: isNew, tuning: tuning, onOpen: onOpen, progress: progress)
        case let (.remote(from), .remote(to)):
            try await SFTPClient.copy(
                RemoteFile(client: from, path: sourcePath), to: RemoteFile(client: to, path: destinationPath),
                mode: mode, isNew: isNew, tuning: tuning, onOpen: onOpen, progress: progress
            )
        case (.local, .local):
            try await LocalCopy.copy(from: sourcePath, to: destinationPath, mode: mode, isNew: isNew, onOpen: onOpen, progress: progress)
        }
    }

    /// Copies permission bits and/or times from `node` to the destination.
    func applyAttributes(_ path: String, from node: TransferNode, permissions: Bool, times: Bool) async throws {
        let perms: UInt32? = permissions ? node.mode & 0o7777 : nil
        let mtime = times ? node.mtime : nil
        if perms == nil, mtime == nil { return }
        switch destination {
        case let .remote(client):
            var attrs = SFTPAttributes(permissions: perms)
            if let mtime {
                attrs.atime = node.atime ?? mtime
                attrs.mtime = mtime
            }
            try await client.setstat(path, attrs)
        case .local:
            if let perms, Darwin.chmod(path, mode_t(perms)) != 0 { throw SFTPError.localError("chmod \(path)") }
            if let mtime {
                var times = [
                    timeval(tv_sec: Int(node.atime ?? mtime), tv_usec: 0),
                    timeval(tv_sec: Int(mtime), tv_usec: 0),
                ]
                guard utimes(path, &times) == 0 else { throw SFTPError.localError("utimes \(path)") }
            }
        }
    }

    static func posixCode(_ error: any Error) -> Int32 {
        guard let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError else { return EIO }
        return Int32(clamping: underlying.code)
    }

    static func localStat(_ path: String, follow: Bool) throws -> TransferNode? {
        var info = Darwin.stat()
        let rc: Int32
        if follow {
            rc = stat(path, &info)
        } else {
            rc = Darwin.lstat(path, &info)
        }
        if rc == 0 { return TransferNode(info) }
        if errno == ENOENT || errno == ENOTDIR { return nil }
        throw SFTPError.localError("stat \(path)")
    }
}
