import Foundation

/// Opens the `sftp` subsystem with `/usr/bin/ssh -s <destination> sftp`, through a ControlMaster
/// socket (docs/spikes.md S6): over a live shared connection no second authentication happens; in
/// standalone mode (`.createIfNeeded`) ssh creates it through the normal askpass flow and keeps it
/// for `controlPersist`, so a terminal opened later reuses it.
public struct OpenSSHSubsystemChannel: SFTPChannelProvider {
    /// How the subsystem uses the shared connection (ssh's `ControlMaster` option).
    public enum ConnectionSharing: String, Sendable {
        /// Only multiplex over a running shared connection (fails when none is running).
        case reuseExisting = "no"
        /// Reuse a shared connection, or create one that persists (standalone SFTP).
        case createIfNeeded = "auto"
    }

    /// `user@host`.
    public var destination: String
    public var port: Int
    /// Must stay under ~86 characters: ssh appends 17 while binding (104-byte sun_path).
    public var controlPath: String
    public var sharing: ConnectionSharing
    /// ControlPersist for `.createIfNeeded` (ssh syntax: seconds, `yes`, `no`).
    public var controlPersist: String
    /// Session `-o` options, most specific first (ssh keeps the first value it sees), e.g.
    /// `UserKnownHostsFile=…`, `IdentityAgent=…`, `IdentitiesOnly=yes`, `IdentityFile=<pub>`.
    public var options: [String]
    /// Extra environment (askpass variables). PATH/HOME/USER/LANG are set here; SSH_AUTH_SOCK never.
    public var environment: [String: String]
    public var executable: String

    public init(
        destination: String, port: Int = 22, controlPath: String, sharing: ConnectionSharing = .reuseExisting,
        controlPersist: String = "60", options: [String] = [], environment: [String: String] = [:],
        executable: String = "/usr/bin/ssh"
    ) {
        self.destination = destination
        self.port = port
        self.controlPath = controlPath
        self.sharing = sharing
        self.controlPersist = controlPersist
        self.options = options
        self.environment = environment
        self.executable = executable
    }

    /// Options shared by the subsystem and the `-O` control commands. Caller options come first.
    public func baseArguments() -> [String] {
        var args = ["-F", "none"]
        for option in options { args += ["-o", option] }
        let keys = Set(options.compactMap { $0.split(separator: "=", maxSplits: 1).first?.lowercased() })
        var defaults = [
            "Port=\(port)",
            "ControlPath=\(controlPath)",
            "GlobalKnownHostsFile=/dev/null",
            "UserKnownHostsFile=/dev/null",
            "StrictHostKeyChecking=yes",
            "IdentityAgent=none",
            "ServerAliveInterval=30",
            "ServerAliveCountMax=3",
            "LogLevel=ERROR",
        ]
        // IdentityFile accumulates instead of "first wins": only disable the defaults
        // (~/.ssh/id_*) when the caller did not name a key.
        if !keys.contains("identityfile") { defaults.append("IdentityFile=none") }
        for option in defaults {
            let key = option.split(separator: "=", maxSplits: 1)[0].lowercased()
            if !keys.contains(key) { args += ["-o", option] }
        }
        return args
    }

    /// Full argument list for the subsystem process.
    public func subsystemArguments() -> [String] {
        var args = baseArguments()
        args += ["-o", "ControlMaster=\(sharing.rawValue)"]
        if sharing == .createIfNeeded { args += ["-o", "ControlPersist=\(controlPersist)"] }
        args += ["-s", destination, "sftp"]
        return args
    }

    /// The explicit child environment (docs/spikes.md rule 3).
    public func processEnvironment() -> [String: String] {
        let info = ProcessInfo.processInfo
        var env: [String: String] = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": NSHomeDirectory(),
            "USER": NSUserName(),
            "LANG": info.environment["LANG"] ?? "en_US.UTF-8",
        ]
        env.merge(environment) { _, new in new }
        env["SSH_AUTH_SOCK"] = nil
        return env
    }

    public func openSFTPChannel() async throws -> any SFTPByteStream {
        // With ControlMaster=no and no socket, ssh would silently open a direct connection.
        if sharing == .reuseExisting, await !isSharedConnectionRunning() {
            throw SFTPError.noConnection("no shared SSH connection is running for \(destination)")
        }
        return try PipeByteStream.spawn(executable: executable, arguments: subsystemArguments(), environment: processEnvironment())
    }

    /// `ssh -O check`: true when a shared connection is listening on `controlPath`.
    public func isSharedConnectionRunning() async -> Bool {
        await runControlCommand("check") == 0
    }

    /// `ssh -O exit`: asks the shared connection to quit (only for one SFTPKit created).
    @discardableResult
    public func stopSharedConnection() async -> Bool {
        await runControlCommand("exit") == 0
    }

    private func runControlCommand(_ command: String) async -> Int32 {
        let args = baseArguments() + ["-O", command, destination]
        let env = processEnvironment()
        let executable = executable
        return await withCheckedContinuation { (cont: CheckedContinuation<Int32, Never>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = args
            process.environment = env
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { @Sendable proc in cont.resume(returning: proc.terminationStatus) }
            do {
                try process.run()
            } catch {
                cont.resume(returning: -1)
            }
        }
    }
}
