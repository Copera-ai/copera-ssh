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
        case .confirmSwitch: ConfirmSwitchScreen(account: account)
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
            SignInWithCoperaButton(account: account)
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

// MARK: Sign in with Copera

/// Opens Copera in the browser; the workspace is chosen on Copera's consent page.
private struct SignInWithCoperaButton: View {
    let account: AccountModel

    var body: some View {
        Button { Task { await account.signInWithCopera() } } label: {
            Label("Sign in with Copera", systemImage: "arrow.up.forward.app")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(AppButtonStyle(kind: .primary, fullWidth: true))
        .keyboardShortcut(.defaultAction)
        .disabled(account.waitingForBrowser || account.busy)
    }
}

private struct SignInScreen: View {
    let account: AccountModel

    var body: some View {
        if account.waitingForBrowser {
            waiting
        } else {
            signIn
        }
    }

    private var waiting: some View {
        GateCard(
            symbol: "globe",
            title: "Waiting for your browser\u{2026}",
            message: "Finish signing in to Copera in your browser and choose a workspace. "
                + "\(AppBrand.displayName()) continues on its own."
        ) {
            ProgressView().controlSize(.regular).padding(.vertical, 4)
            Button("Cancel") { account.cancelBrowserSignIn() }
                .buttonStyle(AppButtonStyle(kind: .secondary, fullWidth: true))
                .keyboardShortcut(.cancelAction)
        }
    }

    private var signIn: some View {
        GateCard(
            symbol: "person.crop.circle",
            title: account.user == nil ? "Sign in" : "Sign in again",
            message: message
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
            SignInWithCoperaButton(account: account)
            AccountErrorLine(text: account.error)
            HStack {
                LinkButton(title: "Back", tint: Palette.textSecondary) { account.cancelSignIn() }
                Spacer()
            }
            .padding(.top, 4)
        }
    }

    private var message: String {
        if let user = account.user {
            return "Your session in \(user.workspaceName) ended. Sign in as \(user.email) to pick up where you left off."
        }
        return "Use your Copera account. You choose the workspace in your browser."
    }
}

// MARK: Another member signed in

/// The member before left changes that were not synced (docs/E2E.md §5.5).
private struct ConfirmSwitchScreen: View {
    let account: AccountModel

    var body: some View {
        GateCard(
            symbol: "exclamationmark.triangle",
            title: "Changes would be lost",
            message: account.pendingSwitch?.message ?? ""
        ) {
            AccountErrorLine(text: account.error)
            Button { Task { await account.continueSwitch() } } label: { BusyLabel(title: "Continue", busy: account.busy) }
                .buttonStyle(AppButtonStyle(kind: .danger, fullWidth: true))
            Button("Cancel") { Task { await account.cancelSwitch() } }
                .buttonStyle(AppButtonStyle(kind: .secondary, fullWidth: true))
                .keyboardShortcut(.cancelAction)
        }
    }
}
