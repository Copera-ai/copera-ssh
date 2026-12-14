import APIKit
import SwiftUI
import SyncKit
import TermioCore

/// The optional security-code check with another member (docs/E2E-vaults.md §7), either side:
/// every state of `VerificationFlow.State`. Close stops the flow; an open check can be resumed
/// from Members (initiator) or the vault switcher (responder).
struct VerificationSheet: View {
    let account: AccountModel
    @Environment(AppModel.self) private var model
    /// "Codes don't match" was pressed in this sheet: explain why a new round started.
    @State private var mismatched = false

    var body: some View {
        if let screen = account.verification {
            SharingModalCard(title: "Verify \(screen.otherName)", closesOnBackdrop: false, onClose: close) {
                content(screen)
                SharingErrorText(account: account)
            } footer: {
                footer(screen)
            }
        }
    }

    // MARK: Body

    @ViewBuilder
    private func content(_ screen: VerificationScreen) -> some View {
        let name = screen.otherName
        let vault = screen.verification.vaultName
        switch screen.state {
        case .incoming:
            if mismatched { mismatchNote }
            HStack(spacing: 12) {
                IconTile(symbol: "checkmark.shield.fill", fill: Palette.tileHost)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(name) wants to compare security codes with you").font(Typo.cardTitle).foregroundStyle(.white)
                    Text("In \(vault)").font(Typo.cardSubtitle).foregroundStyle(Palette.textSecondary)
                }
            }
            SharingText(
                "After you accept, you and \(name) each see a 6-digit code. Compare them over a call or in person. "
                    + "Matching codes prove nobody swapped your keys, and \(name) is marked Verified."
            )
        case .waitingForOther:
            if mismatched { mismatchNote }
            if screen.role == .initiator, screen.verification.status == .pending {
                SharingProgress(text: "Waiting for \(name) to accept")
                SharingText(
                    "\(name) sees the request in the vault switcher of \(AppBrand.displayName()). Keep this open to "
                        + "compare codes, or come back later from Members."
                )
            } else {
                SharingProgress(text: "Waiting for \(name)\u{2026}")
                SharingText("\(name) needs to have \(AppBrand.displayName()) open to continue. Keep this open.")
            }
        case let .showCode(code):
            VStack(alignment: .leading, spacing: 14) {
                CodeDigits(code: code)
                SharingText(SharingCopy.compareHint(with: name))
            }
        case .waitingForOtherConfirm:
            SharingProgress(text: "Waiting for \(name) to confirm the code")
            SharingText("\(name) is marked Verified as soon as they confirm that the codes match too.")
        case .completed:
            SharingOutcome(symbol: "checkmark.seal.fill", tint: Palette.success, title: "\(name) is verified in \(vault).")
            SharingText("Their security key is pinned as Verified. If it ever changes, Members will warn you.")
        case let .ended(status):
            SharingOutcome(symbol: "xmark.circle.fill", tint: Palette.textSecondary, title: SharingCopy.ended(status))
        case let .failed(error):
            SharingOutcome(symbol: "exclamationmark.triangle.fill", tint: Palette.warning, title: "The verification could not continue.")
            SharingText(AccountCopy.describe(error))
        }
    }

    // MARK: Footer

    @ViewBuilder
    private func footer(_ screen: VerificationScreen) -> some View {
        switch screen.state {
        case .incoming:
            Button("Decline") { run { await account.declineVerification() } }
                .buttonStyle(AppButtonStyle(kind: .ghost))
            Spacer()
            closeButton("Later", primary: false)
            Button("Accept") { run { mismatched = false; await account.acceptVerification() } }
                .buttonStyle(AppButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction)
        case .showCode:
            Button("Codes don't match") { run { mismatched = true; await account.verificationCodesDontMatch() } }
                .buttonStyle(AppButtonStyle(kind: .secondary))
            Spacer()
            Button("Codes match") { run { mismatched = false; await account.verificationCodesMatch() } }
                .buttonStyle(AppButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction)
        case .waitingForOther, .waitingForOtherConfirm:
            if screen.role == .initiator {
                Button("Cancel verification") { run { await account.cancelVerification() } }
                    .buttonStyle(AppButtonStyle(kind: .ghost))
            }
            Spacer()
            closeButton("Close", primary: false)
        case .failed:
            closeButton("Close", primary: false)
            Spacer()
            Button("Start over") { run { mismatched = false; await account.verificationCodesDontMatch() } }
                .buttonStyle(AppButtonStyle(kind: .primary))
        case .completed, .ended:
            Spacer()
            closeButton("Done", primary: true)
        }
    }

    // MARK: Shared pieces

    private var mismatchNote: some View {
        SharingBanner(
            symbol: "exclamationmark.shield.fill", tone: .warning, title: "The codes did not match",
            message: SharingCopy.mismatchExplanation
        )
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
        mismatched = false
        Task { await account.closeVerification() }
    }
}
