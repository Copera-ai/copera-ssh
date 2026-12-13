import SwiftUI
import TermioCore

/// Full-window account screens shown instead of the app (welcome, sign in, recovery key,
/// approve this Mac): one centred card on the dark shell.
struct AccountGateView: View {
    let account: AccountModel
    let gate: AccountGate

    var body: some View {
        ScrollView {
            screen
                .frame(maxWidth: .infinity)
                .padding(.vertical, 60)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.sessionShell)
        .disabled(account.busy && gate != .loading)
        .modifier(AccountNoticeToast(account: account))
        .modifier(AccountSignOutGuard(account: account))
    }

    @ViewBuilder private var screen: some View {
        switch gate {
        case .loading:
            VStack(spacing: 12) {
                ProgressView().controlSize(.regular)
                Text("Opening your account\u{2026}").font(Typo.caption).foregroundStyle(Palette.textSecondary)
            }
        case .welcome: WelcomeScreen(account: account)
        case .signIn: SignInScreen(account: account)
        case .recoveryKey: RecoveryKeySetupScreen(account: account)
        case .approveDevice: ApproveThisMacScreen(account: account)
        case .localStoreUnavailable: LocalStoreUnavailableScreen(account: account)
        }
    }
}

// MARK: Welcome

private struct WelcomeScreen: View {
    let account: AccountModel

    var body: some View {
        GateCard(
            symbol: "lock.shield",
            title: "Welcome to \(AppBrand.displayName())",
            message: "Sign in to keep your hosts, keys and vaults in sync across your devices, end-to-end encrypted."
        ) {
            Button("Sign in") { account.screen.authMode = .signIn; Task { await account.chooseSignIn() } }
                .buttonStyle(AppButtonStyle(kind: .primary, fullWidth: true))
            if account.registrationOpen == true {
                Button("Create account") { account.screen.authMode = .register; Task { await account.chooseSignIn() } }
                    .buttonStyle(AppButtonStyle(kind: .secondary, fullWidth: true))
            }
            Divider().overlay(Palette.divider).padding(.vertical, 8)
            Button("Use without an account") { account.chooseLocalOnly() }
                .buttonStyle(AppButtonStyle(kind: .ghost, fullWidth: true))
            Text("Your vaults stay on this Mac only and are not backed up. You can sign in later from Settings.")
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            AccountErrorLine(text: account.error)
        }
    }
}

// MARK: Sign in / register

private struct SignInScreen: View {
    let account: AccountModel
    @State private var email = ""
    @State private var password = ""
    @State private var name = ""

    private var registering: Bool { account.screen.authMode == .register && account.registrationOpen == true }

    var body: some View {
        GateCard(
            symbol: registering ? "person.crop.circle.badge.plus" : "person.crop.circle",
            title: registering ? "Create your account" : "Sign in",
            message: registering
                ? "Your password protects your account. Your vault keys never leave your devices unencrypted."
                : "Use the e-mail and password of your account."
        ) {
            if account.migrateLocalOnReady {
                Label("The items on this Mac will move into your personal vault once you are signed in.",
                      systemImage: "arrow.down.doc")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.surface))
            }
            if registering {
                InputField(icon: "person", placeholder: "Name", text: $name, autoFocus: true)
            }
            InputField(icon: "envelope", placeholder: "E-mail", text: $email, autoFocus: !registering)
            InputField(icon: "key", placeholder: "Password", text: $password, isSecure: true)
                .onSubmit(submit)
            AccountErrorLine(text: account.error)
            Button(action: submit) { BusyLabel(title: registering ? "Create account" : "Sign in", busy: account.busy) }
                .buttonStyle(AppButtonStyle(kind: .primary, fullWidth: true))
                .disabled(!canSubmit)
                .keyboardShortcut(.defaultAction)
            HStack {
                LinkButton(title: "Back", tint: Palette.textSecondary) { account.cancelSignIn() }
                Spacer()
                if account.registrationOpen == true {
                    LinkButton(title: registering ? "I already have an account" : "Create an account") {
                        account.error = nil
                        account.screen.authMode = registering ? .signIn : .register
                    }
                }
            }
            .padding(.top, 4)
        }
    }

    private var canSubmit: Bool {
        !account.busy && email.contains("@") && !password.isEmpty
            && (!registering || !name.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    private func submit() {
        guard canSubmit else { return }
        Task {
            if registering {
                await account.register(email: email, password: password, name: name)
            } else {
                await account.signIn(email: email, password: password)
            }
        }
    }
}
