import SSHTransport
import SwiftUI

/// The question the transport is waiting for, drawn in the connecting column (session tab and SFTP
/// pane): unknown host key, password, passphrase, keyboard-interactive, confirm, notice. The row
/// always starts with Close; with no question pending only Close is shown.
struct PromptCard: View {
    let broker: PromptBroker
    /// Shown in the passphrase prompt instead of a file path.
    var keyLabel: String?
    /// Offer "Save password to host" (vault hosts only, not quick connect).
    var canSavePassword = false
    var onClose: () -> Void

    var body: some View {
        Group {
            if let pending = broker.pending {
                switch pending.question {
                case let .hostKey(key):
                    HostKeyPrompt(key: key, onClose: onClose) { broker.decide($0) }
                case let .auth(prompt):
                    AuthPromptForm(
                        prompt: prompt, keyLabel: keyLabel, canSavePassword: canSavePassword, onClose: onClose
                    ) { broker.answer($0, savePassword: $1) }
                }
            } else {
                HStack {
                    Button("Close", action: onClose).buttonStyle(AppButtonStyle(kind: .secondaryOnShell))
                    Spacer()
                }
            }
        }
        .id(broker.pending?.id)
        .transition(.opacity)
        .animation(.fade, value: broker.pending?.id)
    }
}

/// Unknown host key: fingerprint, Close | Continue | Add and continue.
private struct HostKeyPrompt: View {
    let key: UnknownHostKey
    let onClose: () -> Void
    let decide: (HostKeyDecision) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("New host key").font(Typo.heading).foregroundStyle(.white)
            Text("This is the first connection to \(key.host). Check the fingerprint before you trust it.")
                .font(Typo.body).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            FingerprintText(label: "\(key.keyType) fingerprint", value: key.fingerprint)
            Text("Add it to the known hosts to skip this question next time.")
                .font(Typo.body).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Close", action: onClose).buttonStyle(AppButtonStyle(kind: .secondaryOnShell))
                Spacer()
                Button("Continue") { decide(.trustOnce) }.buttonStyle(AppButtonStyle(kind: .secondaryOnShell))
                Button("Add and continue") { decide(.trustAndSave) }
                    .buttonStyle(AppButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
    }
}

/// Password, passphrase, keyboard-interactive, confirm and notice prompts.
private struct AuthPromptForm: View {
    let prompt: AuthPrompt
    let keyLabel: String?
    let canSavePassword: Bool
    let onClose: () -> Void
    let submit: (String?, Bool) -> Void

    @State private var text = ""
    @State private var savePassword = false
    @FocusState private var focused: Bool

    var body: some View {
        let copy = ConnectionCopy.prompt(prompt, keyLabel: keyLabel)
        VStack(alignment: .leading, spacing: 14) {
            Text(copy.title).font(Typo.heading).foregroundStyle(.white).lineLimit(2)
            if let message = copy.message {
                Text(message).font(Typo.body).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            }
            if let label = copy.fieldLabel {
                InputField(placeholder: label, text: $text, isSecure: copy.isSecure, autoFocus: true)
                    .onSubmit(send)
            }
            if let error = copy.error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(Typo.caption).foregroundStyle(Palette.dangerText)
            }
            if isPassword, canSavePassword {
                Toggle("Save password to host", isOn: $savePassword)
                    .toggleStyle(.checkbox)
                    .font(Typo.body)
                    .foregroundStyle(.white)
            }
            HStack(spacing: 10) {
                Button("Close", action: onClose).buttonStyle(AppButtonStyle(kind: .secondaryOnShell))
                Spacer()
                Button(copy.confirmTitle, action: send)
                    .buttonStyle(AppButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(copy.fieldLabel != nil && text.isEmpty)
            }
            .padding(.top, 4)
        }
    }

    private var isPassword: Bool {
        if case .password = prompt { return true }
        return false
    }

    private func send() {
        let needsText = ConnectionCopy.prompt(prompt, keyLabel: keyLabel).fieldLabel != nil
        guard !needsText || !text.isEmpty else { return }
        switch prompt {
        case .confirm: submit("yes", false)
        case .notice: submit("", false)
        default: submit(text, savePassword)
        }
        text = ""
    }
}
