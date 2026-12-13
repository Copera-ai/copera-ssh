import Foundation
import Synchronization

/// Builds the `/usr/bin/ssh` argument list and environment for one session.
///
/// ssh keeps the *first* value it sees for every `-o` option and for `-p` (docs/spikes.md), so the
/// list is built once, most specific first, and nothing is ever appended as an "override".
struct SSHCommand: Sendable, Equatable {
    var executable = "/usr/bin/ssh"
    var arguments: [String]
    var environment: [String: String]

    struct Inputs: Sendable {
        var request: ConnectionRequest
        var knownHostsFile: String
        var logPath: String
        var askpass: String
        var askpassSocket: String
        var askpassToken: String
        /// Agent socket + the `.pub` that selects the key; nil = no key auth.
        var agentSocket: String?
        var identityFile: String?
        var controlPath: String?
        var legacyOptions: [String]
        /// `-N`, no TTY: a control connection for SFTP (`OpenSSHTransport.openControlConnection`).
        var noShell = false
    }

    static func build(_ inputs: Inputs) -> SSHCommand {
        let request = inputs.request
        var args = ["-F", "none", "-p", String(request.port), "-l", request.username, "-v", "-E", inputs.logPath]
        func option(_ name: String, _ value: String) { args += ["-o", "\(name)=\(value)"] }

        option("UserKnownHostsFile", inputs.knownHostsFile)
        option("GlobalKnownHostsFile", "/dev/null")
        option("StrictHostKeyChecking", "ask")
        option("HashKnownHosts", "no")
        option("UpdateHostKeys", "no")
        option("CheckHostIP", "no")
        if let socket = inputs.agentSocket, let file = inputs.identityFile {
            option("IdentityAgent", socket)
            option("IdentitiesOnly", "yes")
            option("IdentityFile", file)
        } else {
            // Without this ssh probes ~/.ssh/id_* even under -F none.
            option("IdentityAgent", "none")
            option("IdentityFile", "none")
            option("PubkeyAuthentication", "no")
        }
        option("PermitLocalCommand", "yes")
        option("LocalCommand", localCommand(askpass: inputs.askpass))
        option("ConnectTimeout", String(request.connectTimeout))
        option("ServerAliveInterval", String(request.keepalive.interval))
        option("ServerAliveCountMax", String(request.keepalive.countMax))
        switch request.multiplexing {
        case .owner where inputs.controlPath != nil:
            option("ControlMaster", "yes")
            option("ControlPersist", "no")
            option("ControlPath", inputs.controlPath!)
        case .auto where inputs.controlPath != nil:
            option("ControlMaster", "auto")
            option("ControlPersist", "no")
            option("ControlPath", inputs.controlPath!)
        default:
            option("ControlMaster", "no")
            option("ControlPath", "none")
        }
        args += inputs.legacyOptions
        option("BatchMode", "no")
        option("RequestTTY", inputs.noShell ? "no" : "yes")
        option("ForwardAgent", "no")
        option("ForwardX11", "no")
        if inputs.noShell { args.append("-N") }
        args += ["--", request.host]

        var env = Spawner.baseEnvironment()
        env["TERM"] = request.terminal.term
        env["SSH_ASKPASS"] = inputs.askpass
        env["SSH_ASKPASS_REQUIRE"] = "force"
        env["TERMIO_ASKPASS_SOCK"] = inputs.askpassSocket
        env["TERMIO_ASKPASS_TOKEN"] = inputs.askpassToken
        // Deliberately absent: SSH_AUTH_SOCK (never the user's agent), DISPLAY, SHELL.
        return SSHCommand(arguments: args, environment: env)
    }

    /// `LocalCommand` runs through `/bin/sh -c` after `%` expansion: quote the path, escape `%`.
    static func localCommand(askpass: String) -> String {
        let quoted = "'" + askpass.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return quoted.replacingOccurrences(of: "%", with: "%%") + " --event authenticated"
    }
}

/// The per-host "Legacy algorithms" toggle (docs/spikes.md S7): only `+` additions, and only
/// algorithms this ssh still compiles in (an unknown name makes ssh refuse to start).
enum LegacyAlgorithms {
    static let wanted: [(option: String, query: String, algorithms: [String])] = [
        ("KexAlgorithms", "kex", ["diffie-hellman-group14-sha1", "diffie-hellman-group-exchange-sha1", "diffie-hellman-group1-sha1"]),
        ("HostKeyAlgorithms", "key", ["ssh-rsa", "ssh-dss"]),
        ("PubkeyAcceptedAlgorithms", "key", ["ssh-rsa", "ssh-dss"]),
        ("Ciphers", "cipher", ["aes128-cbc", "aes192-cbc", "aes256-cbc", "3des-cbc"]),
        ("MACs", "mac", ["hmac-sha1", "hmac-sha1-96"]),
    ]

    /// `-o Option=+a,b` pairs for the algorithms `supported[query]` contains.
    static func options(supported: [String: Set<String>]) -> [String] {
        wanted.flatMap { entry -> [String] in
            let available = entry.algorithms.filter { supported[entry.query]?.contains($0) ?? false }
            return available.isEmpty ? [] : ["-o", "\(entry.option)=+\(available.joined(separator: ","))"]
        }
    }

    private static let cache = Mutex<[String: Set<String>]?>(nil)

    /// `ssh -Q kex|key|cipher|mac`, run once per process.
    static func supported(ssh: String = "/usr/bin/ssh") -> [String: Set<String>] {
        if let cached = cache.withLock({ $0 }) { return cached }
        var result: [String: Set<String>] = [:]
        for query in Set(wanted.map(\.query)) {
            let (_, output) = Spawner.run(ssh, ["-Q", query])
            result[query] = Set(output.split(whereSeparator: \.isNewline).map(String.init))
        }
        cache.withLock { $0 = result }
        return result
    }
}
