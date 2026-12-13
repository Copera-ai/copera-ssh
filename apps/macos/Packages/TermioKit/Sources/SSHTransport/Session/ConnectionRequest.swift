import Foundation

/// Everything one connection needs: the *effective* host config (after group inheritance), the
/// credentials the vault holds, and who answers prompts.
public struct ConnectionRequest: Sendable {
    public var host: String
    public var port: Int
    public var username: String
    /// Vault password, answered silently to the first password prompt (and the first
    /// keyboard-interactive "Password:"). A retry goes to `prompts`.
    public var password: String?
    /// Key material, loaded into the private agent for this connection.
    public var identity: SessionIdentity?
    /// Typed once into the shell after authentication.
    public var startupCommand: String?
    /// Adds the legacy `+` algorithm options (docs/spikes.md S7). Off by default; offered when a
    /// connection fails with `SSHFailure.negotiation`.
    public var legacyAlgorithms: Bool
    public var keepalive: Keepalive
    /// `ConnectTimeout`, seconds.
    public var connectTimeout: Int
    /// Reserved: must be empty until jump hosts land (Phase 9 stretch).
    public var jumpHosts: [JumpHost]
    public var terminal: TerminalSettings
    public var multiplexing: Multiplexing
    /// Lifetime of the key in the agent; nil = until lock/quit.
    public var keyLifetime: Duration?
    public var prompts: any PromptResponder

    public init(
        host: String, port: Int = 22, username: String, password: String? = nil, identity: SessionIdentity? = nil,
        startupCommand: String? = nil, legacyAlgorithms: Bool = false, keepalive: Keepalive = .standard,
        connectTimeout: Int = 15, jumpHosts: [JumpHost] = [], terminal: TerminalSettings = .init(),
        multiplexing: Multiplexing = .owner, keyLifetime: Duration? = nil, prompts: any PromptResponder
    ) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.identity = identity
        self.startupCommand = startupCommand
        self.legacyAlgorithms = legacyAlgorithms
        self.keepalive = keepalive
        self.connectTimeout = connectTimeout
        self.jumpHosts = jumpHosts
        self.terminal = terminal
        self.multiplexing = multiplexing
        self.keyLifetime = keyLifetime
        self.prompts = prompts
    }

    /// Identifies the server for the ControlPath (`user@host:port` + jump chain).
    var controlKey: String {
        ([JumpHost(host: host, port: port, username: username)] + jumpHosts)
            .map { "\($0.username)@\($0.host):\($0.port)" }.joined(separator: "|")
    }
}

/// The private key for a connection.
public enum SessionIdentity: Sendable {
    /// Already decrypted (e.g. `SSHPrivateKey` parsed from the vault).
    case key(any AgentIdentity)
    /// Encrypted: `unlock` is called with the vault passphrase (if any), then with what the user
    /// types for `AuthPrompt.passphrase(keyPath: nil, isRetry:)`. Throw on a wrong passphrase.
    case encrypted(passphrase: String?, unlock: @Sendable (String) throws -> any AgentIdentity)
}

public struct Keepalive: Sendable, Equatable {
    /// `ServerAliveInterval`, seconds (0 disables).
    public var interval: Int
    /// `ServerAliveCountMax`.
    public var countMax: Int

    public init(interval: Int, countMax: Int) {
        self.interval = interval
        self.countMax = countMax
    }

    public static let standard = Keepalive(interval: 30, countMax: 3)
}

public struct JumpHost: Sendable, Equatable {
    public var host: String
    public var port: Int
    public var username: String

    public init(host: String, port: Int = 22, username: String) {
        self.host = host
        self.port = port
        self.username = username
    }
}

public struct TerminalSettings: Sendable, Equatable {
    public var cols: Int
    public var rows: Int
    /// `TERM` sent to the server.
    public var term: String

    public init(cols: Int = 80, rows: Int = 24, term: String = "xterm-256color") {
        self.cols = cols
        self.rows = rows
        self.term = term
    }
}

/// ControlMaster use for the terminal connection.
public enum Multiplexing: Sendable, Equatable {
    /// `ControlMaster=yes`, `ControlPersist=no`: this tab owns the control socket (SFTP rides on
    /// it); if another tab already owns it, ssh connects on its own. Closing the tab ends it.
    case owner
    /// `ControlMaster=auto`: join a running master (no prompts, no LocalCommand) or become one.
    case auto
    case off
}
