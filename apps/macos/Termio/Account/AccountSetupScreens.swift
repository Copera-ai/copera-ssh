import SwiftUI
import SyncKit
import TermioCore

// MARK: Recovery key (first device)

/// First device of the account: generate the recovery key, show it, then re-type a few groups.
struct RecoveryKeySetupScreen: View {
    let account: AccountModel
    @State private var typed: [Int: String] = [:]

    var body: some View {
        if let shown = account.recovery {
            switch account.screen.recoveryStep {
            case .show: showStep(shown)
            case .confirm: confirmStep(shown)
            }
        } else {
            intro
        }
    }

    private var intro: some View {
        GateCard(
            symbol: "key.viewfinder",
            title: "Create your recovery key",
            message: "Your vaults are encrypted on this Mac before they are synced. The recovery key is the only way "
                + "back in if you lose every signed-in device. Nobody, including us, can reset it for you."
        ) {
            AccountErrorLine(text: account.error)
            Button {
                account.screen.startRecovery()
                typed = [:]
                Task { await account.beginKeySetup() }
            } label: { BusyLabel(title: "Generate recovery key", busy: account.busy) }
                .buttonStyle(AppButtonStyle(kind: .primary, fullWidth: true))
                .keyboardShortcut(.defaultAction)
            SignOutLink(account: account)
        }
    }

    private func showStep(_ shown: RecoveryKeyConfirmation) -> some View {
        GateCard(
            symbol: "key.viewfinder",
            title: "Save your recovery key",
            message: "Store it somewhere safe and offline, like a password manager or a printed copy. "
                + "It is shown only once.",
            width: 480
        ) {
            RecoveryKeyGrid(recoveryKey: shown.recoveryKey)
            RecoveryKeyActions(recoveryKey: shown.recoveryKey, account: account)
            Toggle("I saved it somewhere safe", isOn: Bindable(account.screen).savedRecoveryKey)
                .toggleStyle(.checkbox)
                .font(Typo.body)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
            Button("Continue") { account.screen.recoveryStep = .confirm }
                .buttonStyle(AppButtonStyle(kind: .primary, fullWidth: true))
                .disabled(!account.screen.savedRecoveryKey)
                .keyboardShortcut(.defaultAction)
            SignOutLink(account: account)
        }
    }

    private func confirmStep(_ shown: RecoveryKeyConfirmation) -> some View {
        GateCard(
            symbol: "checkmark.shield",
            title: "Confirm your recovery key",
            message: "Type these groups from the key you saved, to make sure you can read it back."
        ) {
            ForEach(Array(shown.groupsToConfirm.enumerated()), id: \.element) { position, index in
                HStack(spacing: 12) {
                    Text("Group \(index + 1)")
                        .font(Typo.bodyMedium)
                        .foregroundStyle(Palette.textSecondary)
                        .frame(width: 80, alignment: .leading)
                    InputField(placeholder: "XXXX", text: binding(index), autoFocus: position == 0)
                }
            }
            AccountErrorLine(text: account.error)
            Button { submit(shown) } label: { BusyLabel(title: "Finish setup", busy: account.busy) }
                .buttonStyle(AppButtonStyle(kind: .primary, fullWidth: true))
                .disabled(!canSubmit(shown))
                .keyboardShortcut(.defaultAction)
            HStack {
                LinkButton(title: "Show the key again", tint: Palette.textSecondary) {
                    account.error = nil
                    account.screen.recoveryStep = .show
                }
                Spacer()
            }
            .padding(.top, 4)
        }
    }

    private func binding(_ index: Int) -> Binding<String> {
        Binding(get: { typed[index] ?? "" }, set: { typed[index] = $0 })
    }

    private func canSubmit(_ shown: RecoveryKeyConfirmation) -> Bool {
        !account.busy && shown.groupsToConfirm.allSatisfy { !(typed[$0] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private func submit(_ shown: RecoveryKeyConfirmation) {
        guard canSubmit(shown) else { return }
        Task { await account.completeKeySetup(typed: typed) }
    }
}

// MARK: Approve this Mac (new device)

/// The account has keys but this Mac has none: pair with a signed-in device or use the recovery key.
struct ApproveThisMacScreen: View {
    let account: AccountModel
    @State private var recoveryKey = ""

    private var product: String { AppBrand.displayName() }

    var body: some View {
        if account.screen.usesRecoveryKey {
            recoveryForm
        } else {
            pairing
        }
    }

    private var pairing: some View {
        GateCard(
            symbol: "laptopcomputer.and.arrow.down",
            title: "Approve this Mac",
            message: "Your account is already set up on another device. Approve this Mac from there, "
                + "or unlock it with your recovery key."
        ) {
            pairingState
            AccountErrorLine(text: account.error)
            SignOutLink(account: account)
        }
    }

    @ViewBuilder private var pairingState: some View {
        switch account.pairingRequest {
        case .none, .idle?:
            Button("Approve from another device") { account.error = nil; account.startPairing() }
                .buttonStyle(AppButtonStyle(kind: .primary, fullWidth: true))
                .keyboardShortcut(.defaultAction)
            useRecoveryKeyButton
        case .waitingForApprover?:
            WaitingLine(text: "Open \(product) on a device where you are signed in. It will ask to approve this Mac.")
            cancelButton
        case let .showCode(code)?:
            PairingCodeText(code: code)
            Text("Check that the numbers match on your other device.")
                .font(Typo.body).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.center)
            cancelButton
        case .approved?:
            Label("This Mac is approved", systemImage: "checkmark.circle.fill")
                .font(Typo.bodySemibold).foregroundStyle(Palette.success)
            WaitingLine(text: "Opening your vaults\u{2026}")
        case let .failed(error)?:
            Label(AccountCopy.describe(error), systemImage: "xmark.octagon.fill")
                .font(Typo.body).foregroundStyle(Palette.dangerText)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try again") { account.startPairing() }
                .buttonStyle(AppButtonStyle(kind: .primary, fullWidth: true))
                .keyboardShortcut(.defaultAction)
            useRecoveryKeyButton
        }
    }

    private var cancelButton: some View {
        Button("Cancel") { Task { await account.cancelPairing() } }
            .buttonStyle(AppButtonStyle(kind: .secondary, fullWidth: true))
            .keyboardShortcut(.cancelAction)
    }

    private var useRecoveryKeyButton: some View {
        Button("Use recovery key") {
            account.error = nil
            Task { await account.cancelPairing() }
            account.screen.usesRecoveryKey = true
        }
        .buttonStyle(AppButtonStyle(kind: .secondary, fullWidth: true))
    }

    private var recoveryForm: some View {
        GateCard(
            symbol: "key.viewfinder",
            title: "Use your recovery key",
            message: "Enter the 13 groups of your recovery key. Dashes and spaces are optional."
        ) {
            InputField(icon: "key", placeholder: "XXXX-XXXX-XXXX-\u{2026}", text: $recoveryKey, multiline: true, autoFocus: true)
            AccountErrorLine(text: account.error)
            Button { submitRecovery() } label: { BusyLabel(title: "Unlock this Mac", busy: account.busy) }
                .buttonStyle(AppButtonStyle(kind: .primary, fullWidth: true))
                .disabled(account.busy || recoveryKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            HStack {
                LinkButton(title: "Approve from another device instead", tint: Palette.textSecondary) {
                    account.error = nil
                    account.screen.usesRecoveryKey = false
                }
                Spacer()
            }
            .padding(.top, 4)
        }
    }

    private func submitRecovery() {
        let key = recoveryKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        Task { await account.recover(recoveryKey: key) }
    }
}

/// "Sign out" at the bottom of a setup screen.
struct SignOutLink: View {
    let account: AccountModel

    var body: some View {
        LinkButton(title: "Sign out", tint: Palette.textSecondary) {
            account.screen.reset()
            Task { await account.signOut() }
        }
        .padding(.top, 8)
    }
}
