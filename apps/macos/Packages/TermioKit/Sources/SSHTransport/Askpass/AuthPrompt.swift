import Foundation

/// A prompt ssh (or the agent) asked for through `termio-askpass`, already classified.
public enum AuthPrompt: Sendable, Equatable {
    /// `user@host's password:`. `isRetry` = the same prompt came again (the last answer was wrong).
    case password(user: String, host: String, isRetry: Bool)
    /// `Enter passphrase for key '<path>':` or `Enter passphrase for (stdin):` (path nil).
    case passphrase(keyPath: String?, isRetry: Bool)
    /// `(user@host) Password:` / `(user@host) Verification code:` … (PAM, 2FA).
    case keyboardInteractive(user: String, host: String, prompt: String, isRetry: Bool)
    /// Agent confirmation (`SSH_ASKPASS_PROMPT=confirm`): answer "yes" or cancel.
    case confirm(text: String)
    /// Informational notice (`SSH_ASKPASS_PROMPT=none`, e.g. touch a FIDO key). The answer is ignored.
    case notice(text: String)
    /// Anything unrecognised: show the raw text with a free-text field.
    case generic(text: String, isRetry: Bool)

    public var isRetry: Bool {
        switch self {
        case let .password(_, _, retry), let .passphrase(_, retry), let .keyboardInteractive(_, _, _, retry),
             let .generic(_, retry):
            retry
        case .confirm, .notice:
            false
        }
    }

    /// True when the answer is a secret (never log or persist it outside the vault).
    public var isSecret: Bool {
        switch self {
        case .password, .passphrase, .keyboardInteractive, .generic: true
        case .confirm, .notice: false
        }
    }
}

/// The unknown-host question, parsed from ssh's prompt.
public struct UnknownHostKey: Sendable, Equatable {
    /// As ssh prints it, e.g. `[127.0.0.1]:2222`.
    public var host: String
    /// e.g. `ED25519`, `ECDSA`, `RSA`.
    public var keyType: String
    /// `SHA256:…`.
    public var fingerprint: String

    public init(host: String, keyType: String, fingerprint: String) {
        self.host = host
        self.keyType = keyType
        self.fingerprint = fingerprint
    }
}

/// What the user chose in the unknown-host dialog.
public enum HostKeyDecision: Sendable, Equatable {
    /// "Add and continue": accept and save the key in the known-hosts store after auth.
    case trustAndSave
    /// "Continue": accept for this connection only.
    case trustOnce
    /// "Cancel": ssh is terminated.
    case reject
}

/// Answers prompts for one connection. The vault's stored password/passphrase is tried first by
/// the transport; this is called for retries, missing secrets and everything interactive.
/// Called off the main actor; hop to it yourself to show UI.
public protocol PromptResponder: Sendable {
    /// Returns the reply, or nil to cancel (the transport then terminates ssh).
    func respond(to prompt: AuthPrompt) async -> String?
    func confirmHostKey(_ key: UnknownHostKey) async -> HostKeyDecision
}

/// Raw classification of one askpass request (no per-session retry state).
enum PromptKind: Sendable, Equatable {
    case hostKeyUnknown(UnknownHostKey)
    case password(user: String, host: String)
    case passphrase(keyPath: String?)
    case keyboardInteractive(user: String, host: String, prompt: String)
    case confirm(String)
    case notice(String)
    case generic(String)

    func prompt(isRetry: Bool) -> AuthPrompt? {
        switch self {
        case .hostKeyUnknown: nil
        case let .password(user, host): .password(user: user, host: host, isRetry: isRetry)
        case let .passphrase(path): .passphrase(keyPath: path, isRetry: isRetry)
        case let .keyboardInteractive(user, host, text):
            .keyboardInteractive(user: user, host: host, prompt: text, isRetry: isRetry)
        case let .confirm(text): .confirm(text: text)
        case let .notice(text): .notice(text: text)
        case let .generic(text): .generic(text: text, isRetry: isRetry)
        }
    }
}

/// Classifies askpass prompts by their text (docs/spikes.md S1). Only the agent's confirm and the
/// FIDO notice set `SSH_ASKPASS_PROMPT`; everything else arrives without a hint.
enum PromptClassifier {
    static func classify(prompt: String, hint: String?) -> PromptKind {
        let text = prompt.trimmingCharacters(in: .newlines)
        let display = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if hint == "confirm" { return .confirm(display) }
        if hint == "none" { return .notice(display) }
        if text.contains("continue connecting (yes/no") { return .hostKeyUnknown(parseHostKey(text)) }
        if let match = first(#"^Enter passphrase for (?:key '(.+)'|\(stdin\))"#, in: text) {
            return .passphrase(keyPath: match[1])
        }
        if let match = first(#"^\(([^)@]+)@([^)]+)\) (.*)$"#, in: text) {
            let label = (match[3] ?? "").trimmingCharacters(in: .whitespaces)
            return .keyboardInteractive(user: match[1] ?? "", host: match[2] ?? "", prompt: label)
        }
        if let match = first(#"^(.+)@([^@]+)'s password: ?$"#, in: text) {
            return .password(user: match[1] ?? "", host: match[2] ?? "")
        }
        return .generic(display)
    }

    static func parseHostKey(_ text: String) -> UnknownHostKey {
        let host = first(#"authenticity of host '([^']+)'"#, in: text)?[1] ?? ""
        let key = first(#"(\S+) key fingerprint is:? (SHA256:\S+?)\.?(?:\s|$)"#, in: text)
        return UnknownHostKey(host: Self.stripAlias(host), keyType: key?[1] ?? "", fingerprint: key?[2] ?? "")
    }

    /// `[127.0.0.1]:2222 ([127.0.0.1]:2222)` → `[127.0.0.1]:2222`.
    private static func stripAlias(_ host: String) -> String {
        guard let space = host.firstIndex(of: " ") else { return host }
        return String(host[..<space])
    }

    /// Capture groups of the first match (index 0 = whole match; nil = group did not take part).
    static func first(_ pattern: String, in text: String) -> [String?]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (0 ..< match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }
}
