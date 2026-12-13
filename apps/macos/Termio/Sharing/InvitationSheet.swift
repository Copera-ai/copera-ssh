import APIKit
import SwiftUI
import SyncKit
import TermioCore

/// The invitation round on screen, owner or invitee side (docs/E2E.md §7): every state of
/// `OwnerInvitationFlow.State` and `InviteeInvitationFlow.State`. Close stops the flow.
struct InvitationSheet: View {
    let account: AccountModel
    @Environment(AppModel.self) private var model
    /// "Codes don't match" was pressed in this sheet: explain why a new round started.
    @State private var mismatched = false

    var body: some View {
        if let (invitation, state) = account.ownerInvite {
            SharingModalCard(title: "Invite to \(invitation.vaultName)", closesOnBackdrop: false, onClose: close) {
                owner(invitation, state)
                SharingErrorText(account: account)
            } footer: {
                ownerFooter(state)
            }
        } else if let (invitation, state) = account.inviteeInvite {
            SharingModalCard(title: "Invitation to \(invitation.vaultName)", closesOnBackdrop: false, onClose: close) {
                invitee(invitation, state)
                SharingErrorText(account: account)
            } footer: {
                inviteeFooter(invitation, state)
            }
        }
    }

    // MARK: Owner

    @ViewBuilder
    private func owner(_ invitation: APIInvitation, _ state: OwnerInvitationFlow.State) -> some View {
        let name = invitation.inviteeEmail
        switch state {
        case .waitingForInvitee:
            if mismatched { mismatchNote }
            SharingProgress(text: "Waiting for \(name) to accept")
            SharingText("They will find the invitation in their vault switcher. Keep this open to compare codes, or come back later from Members.")
        case .waitingForReveal:
            SharingProgress(text: "\(name) accepted. Preparing the code\u{2026}")
        case let .showCode(code):
            codeBlock(code, with: name)
        case .granting:
            SharingProgress(text: "Sharing the vault key with \(name)\u{2026}")
        case .completed:
            SharingOutcome(symbol: "checkmark.circle.fill", tint: Palette.success, title: "\(name) can now open \(invitation.vaultName).")
            SharingText("Their key is pinned to this vault. If it ever changes, Members will show a warning.")
        case let .closed(status):
            SharingOutcome(symbol: "xmark.circle.fill", tint: Palette.textSecondary, title: SharingCopy.closed(status))
        case let .failed(error):
            SharingOutcome(symbol: "exclamationmark.triangle.fill", tint: Palette.warning, title: "The invitation could not continue.")
            SharingText(AccountCopy.describe(error))
        }
    }

    @ViewBuilder
    private func ownerFooter(_ state: OwnerInvitationFlow.State) -> some View {
        switch state {
        case .showCode:
            Button("Codes don't match") { run { mismatched = true; await account.ownerCodesDontMatch() } }
                .buttonStyle(AppButtonStyle(kind: .secondary))
            Spacer()
            Button("Codes match") { run { mismatched = false; await account.ownerCodesMatch() } }
                .buttonStyle(AppButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction)
        case .waitingForInvitee, .waitingForReveal:
            Button("Cancel invitation") { run { await account.cancelInvitation() } }
                .buttonStyle(AppButtonStyle(kind: .ghost))
            Spacer()
            closeButton("Close", primary: false)
        case .granting:
            Spacer()
            closeButton("Close", primary: false).disabled(true)
        case .failed:
            closeButton("Close", primary: false)
            Spacer()
            Button("Start over") { run { await account.ownerCodesDontMatch() } }
                .buttonStyle(AppButtonStyle(kind: .primary))
        case .completed, .closed:
            Spacer()
            closeButton("Done", primary: true)
        }
    }

    // MARK: Invitee

    @ViewBuilder
    private func invitee(_ invitation: APIInvitation, _ state: InviteeInvitationFlow.State) -> some View {
        let name = invitation.inviterEmail
        switch state {
        case .invited:
            if mismatched { mismatchNote }
            HStack(spacing: 12) {
                IconTile(symbol: "person.2.fill", fill: Palette.tileHost)
                VStack(alignment: .leading, spacing: 2) {
                    Text(invitation.vaultName).font(Typo.cardTitle).foregroundStyle(.white)
                    Text("From \(name) \u{00B7} as \(SharingCopy.role(invitation.role).lowercased())")
                        .font(Typo.cardSubtitle)
                        .foregroundStyle(Palette.textSecondary)
                }
            }
            SharingText("After you accept, you and \(name) each see a 6-digit code. Compare them over a call or in person before the vault is shared.")
        case .waitingForOwner:
            SharingProgress(text: "Waiting for \(name)\u{2026}")
            SharingText("\(name) needs to have the app open to continue. Keep this open.")
        case let .showCode(code):
            codeBlock(code, with: name)
        case .waitingForOwnerGrant:
            SharingProgress(text: "Waiting for \(name) to confirm the code")
            SharingText("The vault appears as soon as \(name) confirms that the codes match. Keep the app open until then.")
        case .completed:
            SharingOutcome(symbol: "checkmark.circle.fill", tint: Palette.success, title: "You joined \(invitation.vaultName).")
            SharingText("Its hosts and keys are syncing to this Mac.")
        case let .closed(status):
            SharingOutcome(symbol: "xmark.circle.fill", tint: Palette.textSecondary, title: SharingCopy.closed(status))
        case let .failed(error):
            SharingOutcome(symbol: "exclamationmark.triangle.fill", tint: Palette.warning, title: "The invitation could not continue.")
            SharingText(AccountCopy.describe(error))
        }
    }

    @ViewBuilder
    private func inviteeFooter(_ invitation: APIInvitation, _ state: InviteeInvitationFlow.State) -> some View {
        switch state {
        case .invited:
            Button("Decline") { run { await account.declineInvitation() } }
                .buttonStyle(AppButtonStyle(kind: .ghost))
            Spacer()
            closeButton("Later", primary: false)
            Button("Accept") { run { mismatched = false; await account.acceptInvitation() } }
                .buttonStyle(AppButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction)
        case .showCode:
            Button("Codes don't match") { run { mismatched = true; await account.inviteeCodesDontMatch() } }
                .buttonStyle(AppButtonStyle(kind: .secondary))
            Spacer()
            Button("Codes match") { run { await account.inviteeCodesMatch() } }
                .buttonStyle(AppButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction)
        case .waitingForOwner, .waitingForOwnerGrant, .failed, .closed:
            Spacer()
            closeButton("Close", primary: false)
        case .completed:
            Spacer()
            Button("Open vault") {
                run {
                    await account.closeInvitation()
                    if let vault = VaultID(invitation.vaultId), model.store.vaults.contains(where: { $0.id == vault }) {
                        await model.switchVault(to: vault)
                    }
                }
            }
            .buttonStyle(AppButtonStyle(kind: .primary))
            .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: Shared pieces

    private func codeBlock(_ code: String, with name: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            CodeDigits(code: code)
            SharingText(SharingCopy.compareHint(with: name))
        }
    }

    private var mismatchNote: some View {
        SharingBanner(symbol: "exclamationmark.shield.fill", tone: .warning, title: "The codes did not match", message: SharingCopy.mismatchExplanation)
    }

    private func closeButton(_ title: String, primary: Bool) -> some View {
        Button(title, action: close)
            .buttonStyle(AppButtonStyle(kind: primary ? .primary : .secondary))
            .keyboardShortcut(.cancelAction)
    }

    private func run(_ action: @escaping @MainActor () async -> Void) {
        Task { await action() }
    }

    private func close() {
        Task { await account.closeInvitation() }
    }
}
