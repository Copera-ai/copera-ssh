import Darwin
import Foundation

extension TransportPaths {
    /// Removes what a killed or crashed app run left under `root`: askpass/agent sockets
    /// (`a<pid>`, `g<pid>`) and session directories (`s/<pid>-…`) whose process is gone, and
    /// control sockets (`c/…`) nobody listens on. Only files are removed; no process is signalled.
    /// Returns the paths removed.
    @discardableResult
    public func sweepStaleArtifacts(isAlive: (pid_t) -> Bool = TransportPaths.isProcessAlive) -> [String] {
        let fm = FileManager.default
        let me = getpid()
        var removed: [String] = []
        func remove(_ path: String) {
            if (try? fm.removeItem(atPath: path)) != nil { removed.append(path) }
        }
        for name in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
            guard let kind = name.first, kind == "a" || kind == "g", let pid = pid_t(name.dropFirst()) else { continue }
            if pid != me, !isAlive(pid) { remove("\(root)/\(name)") }
        }
        for name in (try? fm.contentsOfDirectory(atPath: sessionsDirectory)) ?? [] {
            guard let prefix = name.split(separator: "-").first, let pid = pid_t(prefix) else { continue }
            if pid != me, !isAlive(pid) { remove("\(sessionsDirectory)/\(name)") }
        }
        for name in (try? fm.contentsOfDirectory(atPath: controlDirectory)) ?? [] {
            let path = "\(controlDirectory)/\(name)"
            // `<path>.<random>` is ssh's temporary name between bind and rename: leave young ones.
            if name.contains("."), let modified = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
               modified.timeIntervalSinceNow > -60 { continue }
            if Self.isStaleSocket(path) { remove(path) }
        }
        return removed
    }

    public static func isProcessAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// A Unix socket file that refuses connections (its listener is gone).
    static func isStaleSocket(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK else { return false }
        do {
            let fd = try UnixSocket.connect(path, timeout: 1)
            close(fd)
            return false
        } catch {
            return error == .call("connect", errno: ECONNREFUSED)
        }
    }
}
