import Darwin
import Foundation

/// `posix_spawn` with the hygiene every child of the transport needs: only the descriptors set up
/// in `fileActions` are inherited (`POSIX_SPAWN_CLOEXEC_DEFAULT`), default signal dispositions,
/// an empty signal mask and exactly the environment given.
enum Spawner {
    /// The environment every child starts from (GUI apps don't inherit a login shell's).
    static func baseEnvironment() -> [String: String] {
        let info = ProcessInfo.processInfo
        return [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": NSHomeDirectory(),
            "USER": NSUserName(),
            "LOGNAME": NSUserName(),
            "LANG": info.environment["LANG"].flatMap { $0.isEmpty ? nil : $0 } ?? "en_US.UTF-8",
            "TMPDIR": info.environment["TMPDIR"] ?? NSTemporaryDirectory(),
        ]
    }

    static func spawn(
        path: String, argv: [String], environment: [String: String], newSession: Bool = false,
        fileActions configure: (inout posix_spawn_file_actions_t?) -> Void
    ) throws(SystemError) -> pid_t {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        var flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        if newSession { flags |= POSIX_SPAWN_SETSID }
        posix_spawnattr_setflags(&attr, Int16(flags))
        var all = sigset_t()
        var none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attr, &all)
        posix_spawnattr_setsigmask(&attr, &none)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        configure(&actions)

        let cArgs = argv.map { strdup($0) } + [nil]
        let cEnv = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            cArgs.forEach { free($0) }
            cEnv.forEach { free($0) }
        }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, path, &actions, &attr, cArgs, cEnv)
        guard result == 0 else { throw .call("posix_spawn \(path)", errno: result) }
        return pid
    }

    /// Blocking `waitpid`, retried on EINTR. Returns the raw wait status (0 if already reaped).
    @discardableResult
    static func reap(_ pid: pid_t) -> Int32 {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 {
            if errno != EINTR { return 0 }
        }
        return status
    }

    /// Runs a short command to completion and returns its stdout (stderr discarded).
    static func run(_ path: String, _ args: [String], environment: [String: String] = baseEnvironment()) -> (Int32, String) {
        var pipeFDs: [Int32] = [0, 0]
        guard pipe(&pipeFDs) == 0 else { return (-1, "") }
        let readEnd = pipeFDs[0]
        let writeEnd = pipeFDs[1]
        _ = fcntl(readEnd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(writeEnd, F_SETFD, FD_CLOEXEC)
        defer { close(readEnd) }
        let pid: pid_t
        do {
            pid = try spawn(path: path, argv: [path] + args, environment: environment) { actions in
                posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
                posix_spawn_file_actions_adddup2(&actions, writeEnd, 1)
                posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
            }
        } catch {
            close(writeEnd)
            return (-1, "")
        }
        close(writeEnd)
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(readEnd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            if count <= 0 { break }
            output.append(contentsOf: buffer[0 ..< count])
        }
        let status = ProcessExit(waitStatus: reap(pid))
        return (status.exitCode ?? -1, lossyUTF8(output))
    }
}
