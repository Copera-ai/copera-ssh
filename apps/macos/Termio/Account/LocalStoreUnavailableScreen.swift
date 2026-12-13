import SwiftUI
import TermioCore

/// The vaults on this Mac cannot be opened (missing or wrong keychain key, unreadable file).
/// Nothing was deleted: sign in instead, or start over after an explicit confirmation.
struct LocalStoreUnavailableScreen: View {
    let account: AccountModel
    @State private var confirming = false

    private var reason: String { account.localStoreError?.localizedDescription ?? "The vaults on this Mac could not be opened." }

    var body: some View {
        GateCard(
            symbol: "exclamationmark.lock",
            title: "Your vaults on this Mac cannot be opened",
            message: "\(reason) Nothing was deleted. Sign in to use your account's vaults, or start over with empty vaults on this Mac."
        ) {
            if confirming { confirmation } else { choices }
            AccountErrorLine(text: account.error)
        }
    }

    @ViewBuilder private var choices: some View {
        Button("Sign in instead") {
            account.screen.authMode = .signIn
            Task { await account.chooseSignIn() }
        }
        .buttonStyle(AppButtonStyle(kind: .primary, fullWidth: true))
        .keyboardShortcut(.defaultAction)
        Button("Start over\u{2026}") {
            account.error = nil
            confirming = true
        }
        .buttonStyle(AppButtonStyle(kind: .ghost, fullWidth: true))
    }

    @ViewBuilder private var confirmation: some View {
        Label(
            "Start over deletes the vaults stored on this Mac and their key. Hosts, groups and keys in them "
                + "cannot be recovered. Vaults in your account are not affected.",
            systemImage: "exclamationmark.triangle.fill"
        )
        .font(Typo.caption)
        .foregroundStyle(Palette.dangerText)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.surface))
        Button {
            Task {
                await account.startOverLocalStore()
                if account.error == nil { confirming = false }
            }
        } label: { BusyLabel(title: "Delete and start over", busy: account.busy) }
            .buttonStyle(AppButtonStyle(kind: .danger, fullWidth: true))
        Button("Cancel") { confirming = false }
            .buttonStyle(AppButtonStyle(kind: .ghost, fullWidth: true))
            .keyboardShortcut(.cancelAction)
    }
}
