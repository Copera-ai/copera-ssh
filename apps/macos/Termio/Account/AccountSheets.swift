import SwiftUI
import SyncKit
import TermioCore

/// Sheets over the app for account events (approve a new device, sign-out guard, notices).
struct AccountSheets: ViewModifier {
    let account: AccountModel?

    func body(content: Content) -> some View {
        if let account {
            content
                .sheet(isPresented: approvalShown(account)) {
                    DeviceApprovalSheet(account: account)
                }
                .modifier(AccountSignOutGuard(account: account))
                .modifier(AccountNoticeToast(account: account))
        } else {
            content
        }
    }

    private func approvalShown(_ account: AccountModel) -> Binding<Bool> {
        Binding(get: { account.pairingApproval != nil && !account.screen.approvalInSettings }, set: { shown in
            if !shown, account.pairingApproval != nil { account.dismissApproval() }
        })
    }
}

extension AccountModel {
    /// Closes the approval sheet wherever it is shown.
    func closeApprovalSheet() {
        if pairingApproval != nil { dismissApproval() }
        screen.approvalInSettings = false
    }
}

/// "N changes have not synced. Sign out anyway?" Attached to the app, the gate and Settings.
struct AccountSignOutGuard: ViewModifier {
    let account: AccountModel

    func body(content: Content) -> some View {
        content.alert(title, isPresented: shown) {
            Button("Sign Out Anyway", role: .destructive) {
                let thenSignIn = account.switchesWorkspace
                Task { await account.signOut(force: true, thenSignIn: thenSignIn) }
            }
            Button("Cancel", role: .cancel) { account.unsyncedOnSignOut = nil; account.switchesWorkspace = false }
        } message: {
            Text("Signing out removes the local copy from this Mac, so these changes will be lost.")
        }
    }

    private var title: String {
        let count = account.unsyncedOnSignOut ?? 0
        return "\(count) change\(count == 1 ? " has" : "s have") not synced. Sign out anyway?"
    }

    private var shown: Binding<Bool> {
        Binding(get: { account.unsyncedOnSignOut != nil }, set: { if !$0 { account.unsyncedOnSignOut = nil } })
    }
}

/// A short confirmation at the bottom of the window for `account.notice`; clears after ~4 s.
struct AccountNoticeToast: ViewModifier {
    let account: AccountModel

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let notice = account.notice {
                    Label {
                        Text(notice.text)
                    } icon: {
                        Image(systemName: notice.symbol).foregroundStyle(notice.isWarning ? Palette.warning : Palette.textPrimary)
                    }
                        .font(Typo.bodyMedium)
                        .foregroundStyle(Palette.textPrimary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Palette.popover))
                        .overlay(Capsule().strokeBorder(Palette.popoverBorder))
                        .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
                        .padding(.bottom, 28)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .onTapGesture { account.notice = nil }
                        .task(id: notice) {
                            try? await Task.sleep(for: .seconds(4))
                            if !Task.isCancelled, account.notice == notice { account.notice = nil }
                        }
                }
            }
            .animation(.fade, value: account.notice)
    }
}

/// Trusted device: a new device asks to be approved.
struct DeviceApprovalSheet: View {
    let account: AccountModel

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .padding(28)
        .frame(width: 400)
        .background(Palette.card)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(isWorking)
    }

    private var isWorking: Bool {
        switch account.pairingApproval {
        case .waitingForReveal?, .approving?: true
        default: false
        }
    }

    @ViewBuilder private var content: some View {
        switch account.pairingApproval {
        case let .incoming(deviceName)?:
            header("laptopcomputer.and.arrow.down", "Approve a new device?",
                   "\u{201C}\(deviceName)\u{201D} wants to join your account. Only approve it if you just signed in there.")
            buttons {
                Button("Deny") { Task { await account.denyPairing() } }
                    .buttonStyle(AppButtonStyle(kind: .secondary, fullWidth: true))
                    .keyboardShortcut(.cancelAction)
                Button("Approve") { account.startApproval() }
                    .buttonStyle(AppButtonStyle(kind: .primary, fullWidth: true))
                    .keyboardShortcut(.defaultAction)
            }
        case .waitingForReveal?:
            header("laptopcomputer.and.arrow.down", "Connecting to the new device", nil)
            WaitingLine(text: "Waiting for the other device to show its code\u{2026}").padding(.top, 12)
        case let .confirm(code, deviceName)?:
            header("checkmark.shield", "Do the numbers match?",
                   "Allow \u{201C}\(deviceName)\u{201D} only if it shows the same numbers. It will be able to open all your vaults.")
            PairingCodeText(code: code).padding(.top, 8)
            buttons {
                Button("They don\u{2019}t match") { Task { await account.denyPairing() } }
                    .buttonStyle(AppButtonStyle(kind: .secondary, fullWidth: true))
                    .keyboardShortcut(.cancelAction)
                Button("The numbers match") { Task { await account.approvePairing() } }
                    .buttonStyle(AppButtonStyle(kind: .primary, fullWidth: true))
                    .keyboardShortcut(.defaultAction)
            }
        case .approving?:
            header("checkmark.shield", "Approving\u{2026}", nil)
            WaitingLine(text: "Sending the account keys to the new device.").padding(.top, 12)
        case .approved?:
            header("checkmark.circle", "Device approved", "The new device can now open your vaults.")
            doneButton
        case .denied?:
            header("xmark.circle", "Device not approved", "The request was declined. Nothing was shared with that device.")
            doneButton
        case let .failed(error)?:
            header("exclamationmark.triangle", "Approval failed", AccountCopy.describe(error))
            doneButton
        case .none:
            EmptyView()
        }
    }

    private func header(_ symbol: String, _ title: String, _ message: String?) -> some View {
        VStack(spacing: 10) {
            IconTile(symbol: symbol, fill: Palette.tileHost, size: 44)
            Text(title).font(Typo.emptyTitle).foregroundStyle(Palette.textPrimary).multilineTextAlignment(.center)
            if let message {
                Text(message)
                    .font(Typo.body)
                    .foregroundStyle(Palette.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func buttons(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: Metrics.fieldGap) { content() }.padding(.top, 22)
    }

    private var doneButton: some View {
        Button("Done") { account.closeApprovalSheet() }
            .buttonStyle(AppButtonStyle(kind: .primary, fullWidth: true))
            .keyboardShortcut(.defaultAction)
            .padding(.top, 22)
    }
}
