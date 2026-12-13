import Foundation
import SSHTransport

/// User-facing text for prompts and failures (our own wording; secrets never appear here).
enum ConnectionCopy {
    struct PromptText: Equatable {
        var title: String
        var message: String?
        var fieldLabel: String?
        /// Masked input.
        var isSecure: Bool
        var error: String?
        var confirmTitle: String
    }

    static func prompt(_ prompt: AuthPrompt, keyLabel: String?) -> PromptText {
        switch prompt {
        case let .password(user, host, isRetry):
            PromptText(
                title: "Password for \(user)@\(host)", message: nil, fieldLabel: "Password", isSecure: true,
                error: isRetry ? "That password did not work. Try again." : nil, confirmTitle: "Continue"
            )
        case let .passphrase(path, isRetry):
            PromptText(
                title: "Unlock key", message: "Enter the passphrase for \(keyLabel.map { "\u{201C}\($0)\u{201D}" } ?? path ?? "the key").",
                fieldLabel: "Passphrase", isSecure: true,
                error: isRetry ? "Wrong passphrase. Try again." : nil, confirmTitle: "Unlock"
            )
        case let .keyboardInteractive(user, host, text, isRetry):
            PromptText(
                title: "\(user)@\(host) asks", message: text.isEmpty ? nil : text, fieldLabel: label(for: text),
                isSecure: !looksLikeCode(text), error: isRetry ? "The server did not accept that answer. Try again." : nil,
                confirmTitle: "Continue"
            )
        case let .confirm(text):
            PromptText(title: "Confirm", message: text, fieldLabel: nil, isSecure: false, error: nil, confirmTitle: "Allow")
        case let .notice(text):
            PromptText(title: "Notice", message: text, fieldLabel: nil, isSecure: false, error: nil, confirmTitle: "OK")
        case let .generic(text, isRetry):
            PromptText(
                title: "The server asks", message: text, fieldLabel: "Answer", isSecure: true,
                error: isRetry ? "That answer was not accepted. Try again." : nil, confirmTitle: "Continue"
            )
        }
    }

    /// Verification codes are not secret enough to hide while typing.
    static func looksLikeCode(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["code", "otp", "token", "verification"].contains { lower.contains($0) }
    }

    private static func label(for text: String) -> String {
        looksLikeCode(text) ? "Code" : "Answer"
    }

    struct FailureText: Equatable {
        var title: String
        var detail: String
    }

    static func failure(_ failure: SSHFailure) -> FailureText {
        switch failure {
        case let .dns(host):
            FailureText(title: "Address not found", detail: "\(host) could not be resolved. Check the address in the host settings.")
        case let .refused(host, port):
            FailureText(title: "Connection refused", detail: "\(host) is not accepting SSH connections on port \(port).")
        case let .unreachable(why):
            FailureText(title: "Host unreachable", detail: why)
        case .timeout:
            FailureText(title: "Connection timed out", detail: "The server did not answer in time.")
        case let .authFailed(methods):
            FailureText(
                title: "Authentication failed",
                detail: methods.isEmpty ? "The server rejected the credentials." :
                    "The server rejected the credentials. It accepts: \(methods.joined(separator: ", "))."
            )
        case let .hostKeyChanged(change):
            FailureText(title: "Host key changed", detail: "The key presented by \(change.host) is not the one you trusted before.")
        case .hostKeyRejected:
            FailureText(title: "Host key not trusted", detail: "The connection was stopped before logging in.")
        case let .negotiation(what, offer):
            FailureText(
                title: "No common \(what)",
                detail: "The server only offers \(offer.joined(separator: ", ")). Older servers need legacy algorithms enabled."
            )
        case .closedByRemote:
            FailureText(title: "Connection closed", detail: "The server closed the connection.")
        case .keepaliveTimeout:
            FailureText(title: "Server stopped responding", detail: "No answer to keepalive messages.")
        case .cancelled:
            FailureText(title: "Cancelled", detail: "The connection was cancelled.")
        case let .setup(why):
            FailureText(title: "Could not start the connection", detail: why)
        case let .other(code, _):
            FailureText(title: "Connection failed", detail: "ssh exited with status \(code.map(String.init) ?? "unknown").")
        }
    }
}
