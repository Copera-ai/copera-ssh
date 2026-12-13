import Foundation

/// Reads ssh's `-v` log (docs/spikes.md S5): stage markers line by line, and the failure class
/// once ssh has exited.
enum LogAnalyzer {
    /// What one log line means for the session.
    enum Event: Equatable {
        case stage(SessionStage)
        case exitStatus(Int32)
        /// `auto-mux: Trying existing master`: authentication is skipped if a master answers.
        case muxAttempt
    }

    static func event(for rawLine: String) -> Event? {
        let line = rawLine.hasPrefix("debug1: ") ? String(rawLine.dropFirst(8)) : rawLine
        if line.hasPrefix("Connecting to ") {
            let address = PromptClassifier.first(#"^Connecting to \S+ \[([^\]]+)\]"#, in: line).flatMap { $0[1] }
            return .stage(.connecting(address: address))
        }
        if line.hasPrefix("Server host key: ") {
            let parts = line.dropFirst("Server host key: ".count).split(separator: " ")
            let type = parts.first.map(String.init) ?? ""
            return .stage(.hostKey(keyType: KnownHostEntry.displayName(forWireType: type), fingerprint: parts.count > 1 ? String(parts[1]) : ""))
        }
        if line.hasPrefix("Next authentication method: ") {
            return .stage(.authenticating(method: String(line.dropFirst("Next authentication method: ".count))))
        }
        if line.hasPrefix("Authentications that can continue: ") { return .stage(.authenticating(method: nil)) }
        if line.hasPrefix("Authenticated to ") { return .stage(.authenticated) }
        if line.hasPrefix("Entering interactive session.") { return .stage(.shell) }
        if line.hasPrefix("auto-mux: Trying existing master") { return .muxAttempt }
        // A mux client attached to a running master: no auth, no LocalCommand.
        if line.contains("mux_client_request_session: master session id") { return .stage(.shell) }
        // ssh prints `Exit status -1` when the server never sent one (the connection dropped).
        if let match = PromptClassifier.first(#"^Exit status (-?\d+)"#, in: line), let code = match[1].flatMap({ Int32($0) }) {
            return code >= 0 ? .exitStatus(code) : nil
        }
        return nil
    }

    /// Classifies an ssh exit with status 255 and no `Exit status` line. `lines` = the log plus the
    /// PTY tail (where `Connection to X closed by remote host.` lands).
    struct Context {
        var host: String
        var port: Int
        var wasAuthenticated = false
        var legacyEnabled = false
        var knownHosts: KnownHostsFile?
        var exitCode: Int32? = 255
    }

    static func classify(_ lines: [String], _ context: Context) -> SSHFailure {
        let (host, port, knownHosts) = (context.host, context.port, context.knownHosts)
        let text = lines.joined(separator: "\n")
        if context.wasAuthenticated {
            // After auth the PTY tail is remote output: only trust ssh's own keepalive marker.
            let keepalive = PromptClassifier.first(#"Timeout, server .* not responding"#, in: text) != nil
            return keepalive ? .keepaliveTimeout : .closedByRemote
        }
        if text.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") {
            return .hostKeyChanged(hostKeyChange(text, host: host, port: port, knownHosts: knownHosts))
        }
        if text.contains("Host key verification failed.") { return .hostKeyRejected }
        if text.contains("Could not resolve hostname") { return .dns(host: host) }
        if text.contains("Connection refused") { return .refused(host: host, port: port) }
        if let match = PromptClassifier.first(#"Unable to negotiate with .*: no matching (.+?) found\. Their offer: (\S*)"#, in: text) {
            let offer = (match[2] ?? "").split(separator: ",").map(String.init)
            return .negotiation(what: match[1] ?? "algorithm", theirOffer: offer)
        }
        if !context.legacyEnabled, text.contains("no mutual signature algorithm"), text.contains("Permission denied") {
            return .negotiation(what: "signature algorithm", theirOffer: [])
        }
        if let match = PromptClassifier.first(#"Permission denied \(([^)]*)\)"#, in: text) {
            return .authFailed(methods: (match[1] ?? "").split(separator: ",").map(String.init))
        }
        if PromptClassifier.first(#"Timeout, server .* not responding"#, in: text) != nil { return .keepaliveTimeout }
        if text.contains("timed out") { return .timeout }
        for marker in ["No route to host", "Network is unreachable", "Host is down"] where text.contains(marker) {
            return .unreachable(marker)
        }
        let remoteClose = ["closed by remote host", "Connection closed by", "Connection reset by", "Broken pipe"]
        if remoteClose.contains(where: text.contains) { return .closedByRemote }
        return .other(exitCode: context.exitCode, lastLines: Array(lines.suffix(20)))
    }

    private static func hostKeyChange(_ text: String, host: String, port: Int, knownHosts: KnownHostsFile?) -> HostKeyChange {
        let presented = PromptClassifier.first(#"key sent by the remote host is\s+(SHA256:[A-Za-z0-9+/=]+)"#, in: text).flatMap { $0[1] }
        let offending = PromptClassifier.first(#"Offending (\S+) key in (.+):(\d+)"#, in: text)
        let typeName = offending.flatMap { $0[1] } ?? PromptClassifier.first(#"The fingerprint for the (\S+) key"#, in: text).flatMap { $0[1] }
        let lineNumber = offending?[3].flatMap { Int($0) }
        var stored = lineNumber.flatMap { knownHosts?.entry(atLine: $0) }
        if stored == nil, let typeName {
            stored = knownHosts?.rendered.first { $0.displayKeyType == typeName }
        }
        let sshHost = PromptClassifier.first(#"Host key for (\S+) has changed"#, in: text).flatMap { $0[1] }
        return HostKeyChange(
            host: sshHost ?? KnownHostEntry.pattern(host: host, port: port),
            keyType: typeName ?? stored?.displayKeyType ?? "",
            expectedFingerprint: stored?.fingerprint,
            presentedFingerprint: presented ?? "",
            storedEntry: stored
        )
    }
}
