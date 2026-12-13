import SSHTransport
import SwiftUI
import TermioCore

/// The connecting column: header, step track, then the current question, the missing-username
/// form, or the failure card with its log.
struct ConnectingScreen: View {
    @Bindable var runtime: SessionRuntime
    let context: SessionContext
    let onEditHost: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ConnectionHeader(
                    title: context.tab.displayTitle, endpoint: runtime.plan?.endpoint ?? "SSH",
                    showsLogs: runtime.showsLogs, logLines: runtime.logLines
                ) { runtime.showsLogs.toggle() }
                ConnectionTrackView(track: track)
                    .padding(.top, 26)
                content
                    .padding(.top, 36)
                if runtime.showsLogs, !isFailed {
                    ConnectionLogCard(lines: runtime.logLines).padding(.top, 24)
                }
            }
            .frame(width: ConnectingLayout.columnWidth)
            .padding(.top, ConnectingLayout.topInset)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
    }

    // MARK: State

    private var needsUsername: Bool { runtime.problem == .missingUsername }

    private var isFailed: Bool {
        if case .unreadableKey = runtime.problem { return true }
        return runtime.stage?.failure != nil
    }

    private var track: ConnectionTrack {
        var stage = runtime.stage
        if case let .unreadableKey(_, reason) = runtime.problem { stage = .failed(.setup(reason)) }
        if needsUsername { stage = nil }
        return ConnectionTrack(
            stage: stage, showsHostKeyStep: runtime.askedHostKey,
            waitingForUser: needsUsername || runtime.broker.pending != nil
        )
    }

    @ViewBuilder private var content: some View {
        if needsUsername {
            UsernameForm(canSave: !runtime.isQuickConnect, onClose: context.close) { name, save in
                runtime.provideUsername(name, save: save)
            }
        } else if case let .unreadableKey(label, reason) = runtime.problem {
            FailureCard(
                text: .init(title: label.isEmpty ? "Cannot connect" : "The key \u{201C}\(label)\u{201D} cannot be used", detail: reason),
                logLines: [], canEditHost: !runtime.isQuickConnect, offersLegacy: false,
                onClose: context.close, onEditHost: onEditHost, onStartOver: { runtime.start() }, onLegacy: {}
            )
        } else if case let .failed(.hostKeyChanged(change)) = runtime.stage {
            HostKeyChangedCard(change: change, onClose: context.close, onReplace: { runtime.replaceHostKeyAndReconnect() })
        } else if let failure = runtime.stage?.failure {
            FailureCard(
                text: ConnectionCopy.failure(failure), logLines: runtime.logLines, canEditHost: !runtime.isQuickConnect,
                offersLegacy: failure.suggestsLegacyAlgorithms,
                onClose: context.close, onEditHost: onEditHost, onStartOver: { runtime.start() }, onLegacy: { runtime.enableLegacyAndRetry() }
            )
        } else {
            PromptCard(
                broker: runtime.broker, keyLabel: runtime.plan?.key?.label, canSavePassword: runtime.canSavePassword,
                onClose: context.close
            )
        }
    }
}

/// No username anywhere in the host's chain: ask for one.
private struct UsernameForm: View {
    let canSave: Bool
    let onClose: () -> Void
    let submit: (String, Bool) -> Void
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Who do you log in as?").font(Typo.heading).foregroundStyle(.white)
            InputField(placeholder: "Username", text: $name, autoFocus: true)
                .onSubmit { send(save: canSave) }
            HStack(spacing: 10) {
                Button("Close", action: onClose).buttonStyle(AppButtonStyle(kind: .secondaryOnShell))
                Spacer()
                if canSave {
                    Button("Continue") { send(save: false) }
                        .buttonStyle(AppButtonStyle(kind: .secondaryOnShell))
                        .disabled(isBlank)
                }
                Button(canSave ? "Continue & Save" : "Continue") { send(save: canSave) }
                    .buttonStyle(AppButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(isBlank)
            }
            .padding(.top, 4)
        }
    }

    private var isBlank: Bool { name.trimmingCharacters(in: .whitespaces).isEmpty }

    private func send(save: Bool) {
        guard !isBlank else { return }
        submit(name, save)
    }
}

/// Connection failed: red heading, the reason, ssh's log, Close / Edit host / Start over.
private struct FailureCard: View {
    let text: ConnectionCopy.FailureText
    let logLines: [String]
    let canEditHost: Bool
    let offersLegacy: Bool
    let onClose: () -> Void
    let onEditHost: () -> Void
    let onStartOver: () -> Void
    let onLegacy: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ConnectionMessage(title: text.title, detail: text.detail)
            if !logLines.isEmpty { ConnectionLogCard(lines: logLines) }
            if offersLegacy {
                Button("Enable legacy algorithms and retry", action: onLegacy)
                    .buttonStyle(AppButtonStyle(kind: .primary, fullWidth: true))
                Text("Turns on older key exchange, host key and cipher algorithms for this host only.")
                    .font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, -8)
            }
            HStack(spacing: 10) {
                Button("Close", action: onClose).buttonStyle(AppButtonStyle(kind: .secondaryOnShell))
                if canEditHost {
                    Button("Edit host", action: onEditHost).buttonStyle(AppButtonStyle(kind: .secondaryOnShell))
                }
                Spacer()
                Button("Start over", action: onStartOver)
                    .buttonStyle(AppButtonStyle(kind: offersLegacy ? .secondaryOnShell : .primary))
                    .keyboardShortcut(offersLegacy ? nil : .defaultAction)
            }
        }
    }
}

/// Blocking: the server's key differs from the trusted one. Replacing it is explicit.
private struct HostKeyChangedCard: View {
    let change: HostKeyChange
    let onClose: () -> Void
    let onReplace: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.shield.fill").font(.system(size: 20)).foregroundStyle(Palette.danger)
                Text("The host key has changed").font(Typo.heading).foregroundStyle(.white)
            }
            Text(
                "\(change.host) presented a different \(change.keyType) key than the one you trusted. "
                    + "The server may have been reinstalled, or someone may be intercepting the connection. "
                    + "Only continue if you know why the key changed."
            )
            .font(Typo.body).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            FingerprintText(label: "Trusted fingerprint", value: change.expectedFingerprint ?? "Unknown")
            FingerprintText(label: "Presented fingerprint", value: change.presentedFingerprint)
            HStack(spacing: 10) {
                Button("Close", action: onClose).buttonStyle(AppButtonStyle(kind: .secondaryOnShell))
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Remove old key and continue", action: onReplace).buttonStyle(AppButtonStyle(kind: .danger))
            }
            .padding(.top, 4)
        }
    }
}
