import CryptoKit
import Darwin
import Foundation

/// Short, private filesystem locations for sockets and per-session files.
///
/// Everything lives under one 0700 directory (default `$TMPDIR/termio`). Unix socket paths are
/// limited to 104 bytes and ssh appends 17 characters to a ControlPath while binding, so names are
/// kept to a few characters (docs/spikes.md S6).
public struct TransportPaths: Sendable, Equatable {
    public let root: String

    /// `root` must be short (≤ 60 characters is safe). It is created 0700 on demand.
    public init(root: String) {
        self.root = root.hasSuffix("/") ? String(root.dropLast()) : root
    }

    /// `$TMPDIR/termio` (per-user), or `/tmp/termio-<uid>` when `$TMPDIR` would make the
    /// ControlPath too long.
    public static func standard() -> TransportPaths {
        let tmp = ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()
        let candidate = TransportPaths(root: (tmp.hasSuffix("/") ? tmp : tmp + "/") + "termio")
        if candidate.controlPath(forKey: "x").utf8.count <= maxControlPathLength { return candidate }
        return TransportPaths(root: "/tmp/termio-\(getuid())")
    }

    /// ssh binds `<ControlPath>.<16 random chars>` first, so leave room for that.
    static let maxControlPathLength = UnixSocket.maxPathLength - 18

    /// One askpass listener per process.
    public var askpassSocket: String { "\(root)/a\(getpid())" }
    /// One private agent per process.
    public var agentSocket: String { "\(root)/g\(getpid())" }
    var sessionsDirectory: String { "\(root)/s" }
    var controlDirectory: String { "\(root)/c" }

    /// `<root>/c/<16 hex of SHA-256(key)>`; `key` is `user@host:port` plus the jump chain.
    public func controlPath(forKey key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return "\(controlDirectory)/\(digest)"
    }

    /// Creates `root` and its subdirectories with mode 0700 and checks that `root` is a real
    /// directory owned by us (not a symlink planted by someone else).
    func prepare() throws(SystemError) {
        for dir in [root, sessionsDirectory, controlDirectory] {
            try Self.makePrivateDirectory(dir)
        }
    }

    /// A fresh 0700 directory for one session.
    func makeSessionDirectory() throws(SystemError) -> String {
        try prepare()
        // `<pid>-<hex>`: the sweep can tell whose directory it is.
        let path = "\(sessionsDirectory)/\(getpid())-\(Secrets.randomHex(bytes: 4))"
        try Self.makePrivateDirectory(path)
        return path
    }

    static func makePrivateDirectory(_ path: String) throws(SystemError) {
        if mkdir(path, 0o700) != 0, errno != EEXIST { throw .last("mkdir") }
        var info = stat()
        guard lstat(path, &info) == 0 else { throw .last("lstat") }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
            throw .protocolViolation("\(path) is not a directory owned by the current user")
        }
        if info.st_mode & 0o777 != 0o700 { chmod(path, 0o700) }
    }

    /// Recursively removes a directory created by `makeSessionDirectory`.
    static func remove(_ path: String) {
        try? FileManager.default.removeItem(atPath: path)
    }
}

/// Where the two bundled helpers live. The app passes `.bundled()`; tests pass the SwiftPM build
/// directory.
public struct HelperLocator: Sendable, Equatable {
    /// `termio-askpass`: `SSH_ASKPASS` and the `LocalCommand` "authenticated" signal.
    public var askpass: String
    /// `termio-pty`: makes the PTY replica the controlling terminal, then execs ssh.
    public var pty: String

    public init(askpass: String, pty: String) {
        self.askpass = askpass
        self.pty = pty
    }

    /// Both helpers in one directory.
    public init(directory: String) {
        self.init(askpass: directory + "/termio-askpass", pty: directory + "/termio-pty")
    }

    /// `<App>.app/Contents/Helpers/`.
    public static func bundled(in bundle: Bundle = .main) -> HelperLocator {
        HelperLocator(directory: bundle.bundleURL.appendingPathComponent("Contents/Helpers").path)
    }

    /// Both files exist and are executable.
    public var isValid: Bool {
        access(askpass, X_OK) == 0 && access(pty, X_OK) == 0
    }
}
