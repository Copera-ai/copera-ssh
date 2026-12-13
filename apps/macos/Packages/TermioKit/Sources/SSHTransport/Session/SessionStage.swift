import Foundation

/// Where a connection is. Stages only move forward; `failed`/`closed` are final.
public enum SessionStage: Sendable, Equatable {
    /// ssh was spawned; resolving the name.
    case resolving
    /// TCP connect in progress (`address` = the resolved IP when ssh logged it).
    case connecting(address: String?)
    /// The server presented its key; known keys pass silently, unknown ones prompt.
    case hostKey(keyType: String, fingerprint: String)
    /// Trying an auth method (`publickey`, `password`, `keyboard-interactive`…), nil = not yet known.
    case authenticating(method: String?)
    case authenticated
    /// Interactive session open: the PTY carries the remote shell.
    case shell
    case failed(SSHFailure)
    /// ssh ended after a session (or after `disconnect()`); the remote exit status when known.
    case closed(exitCode: Int32?)

    var rank: Int {
        switch self {
        case .resolving: 0
        case .connecting: 1
        case .hostKey: 2
        case .authenticating: 3
        case .authenticated: 4
        case .shell: 5
        case .failed, .closed: 6
        }
    }

    public var isFinal: Bool { rank == 6 }

    /// For the UI: the failure when the stage is `.failed`.
    public var failure: SSHFailure? {
        if case let .failed(failure) = self { return failure }
        return nil
    }
}

/// Why a connection failed (classified from ssh's exit status and its `-v` log, docs/spikes.md S5).
public enum SSHFailure: Error, Sendable, Equatable, CustomStringConvertible {
    case dns(host: String)
    case refused(host: String, port: Int)
    case unreachable(String)
    case timeout
    case authFailed(methods: [String])
    /// Blocking: the server's key differs from the stored one. Never auto-replaced.
    case hostKeyChanged(HostKeyChange)
    /// The user (or askpass) rejected an unknown host key.
    case hostKeyRejected
    /// The server only offers algorithms we don't enable by default. `what` is e.g.
    /// `key exchange method`, `host key type`, `cipher`, `MAC`, `signature algorithm`.
    /// The UI offers "Enable legacy algorithms for this host and retry".
    case negotiation(what: String, theirOffer: [String])
    case closedByRemote
    case keepaliveTimeout
    case cancelled
    case setup(String)
    case other(exitCode: Int32?, lastLines: [String])

    public var description: String {
        switch self {
        case let .dns(host): "Could not resolve \(host)"
        case let .refused(host, port): "Connection to \(host) port \(port) was refused"
        case let .unreachable(why): "Host unreachable: \(why)"
        case .timeout: "Connection timed out"
        case let .authFailed(methods): "Authentication failed (\(methods.joined(separator: ", ")))"
        case let .hostKeyChanged(change): "The host key for \(change.host) has changed"
        case .hostKeyRejected: "Host key not accepted"
        case let .negotiation(what, offer): "No matching \(what); the server offers \(offer.joined(separator: ", "))"
        case .closedByRemote: "Connection closed by the remote host"
        case .keepaliveTimeout: "The server stopped responding"
        case .cancelled: "Cancelled"
        case let .setup(why): "Could not start ssh: \(why)"
        case let .other(code, _): "ssh exited with status \(code.map(String.init) ?? "?")"
        }
    }

    /// True when enabling the host's legacy-algorithms toggle may fix it.
    public var suggestsLegacyAlgorithms: Bool {
        if case .negotiation = self { return true }
        return false
    }

    /// Worth an automatic reconnect (network trouble), as opposed to a decision or a credential.
    public var isTransient: Bool {
        switch self {
        case .timeout, .closedByRemote, .keepaliveTimeout, .unreachable, .refused: true
        default: false
        }
    }
}

/// Details for the changed-host-key sheet.
public struct HostKeyChange: Sendable, Equatable {
    /// As ssh names it, e.g. `[127.0.0.1]:2222`.
    public var host: String
    /// Display type (`ED25519`, `ECDSA`, `RSA`).
    public var keyType: String
    /// The stored key's fingerprint (nil if the store entry could not be matched).
    public var expectedFingerprint: String?
    /// What the server presented now.
    public var presentedFingerprint: String
    /// The store entry to replace (wire type), for "Replace key and connect".
    public var storedEntry: KnownHostEntry?

    public init(
        host: String, keyType: String, expectedFingerprint: String?, presentedFingerprint: String,
        storedEntry: KnownHostEntry? = nil
    ) {
        self.host = host
        self.keyType = keyType
        self.expectedFingerprint = expectedFingerprint
        self.presentedFingerprint = presentedFingerprint
        self.storedEntry = storedEntry
    }
}
