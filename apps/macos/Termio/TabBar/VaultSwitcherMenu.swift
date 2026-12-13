import APIKit
import SwiftUI
import TermioCore

/// Vault switcher: each vault with a check on the current one, `New shared vault…`, and the
/// incoming invitations. Signed out: `New vault…`, rename/delete of the vaults on this Mac
/// (context menu, not the personal vault) and `Sign in to sync…`.
struct VaultSwitcherMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(model.store.vaults) { vault in
                MenuRow(symbol: "shield.lefthalf.filled", title: vault.name, subtitle: subtitle(vault)) {
                    Task { await model.switchVault(to: vault.id) }
                } trailing: {
                    if vault.id == model.store.currentVaultID { CheckBadge() }
                }
                .contextMenu {
                    if vault.kind == .shared, let account = model.account, account.isReady {
                        Button("Members\u{2026}") { openMembers(vault.id, account) }
                    }
                    if vault.kind != .personal, let account = model.account, account.managesLocalVaults {
                        Button("Rename\u{2026}") { open(.renameLocalVault(vault.id), account) }
                        Button("Delete\u{2026}", role: .destructive) { requestDelete(vault, account) }
                    }
                }
            }
            divider
            accountRows
        }
        .popoverSurface(width: 270)
    }

    @ViewBuilder private var accountRows: some View {
        if let account = model.account, account.isReady {
            MenuRow(symbol: "plus", title: "New shared vault\u{2026}") {
                model.overlay = nil
                model.sharing.open(.newVault, account: account)
            }
            let incoming = openInvitations(account)
            if !incoming.isEmpty {
                divider
                Text("Invitations")
                    .font(Typo.caption.weight(.semibold))
                    .foregroundStyle(Palette.textSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                ForEach(incoming, id: \.id) { invitation in
                    MenuRow(symbol: "envelope.fill", title: invitation.vaultName, subtitle: "From \(invitation.inviterEmail)") {
                        model.overlay = nil
                        account.error = nil
                        account.openInvitation(invitation)
                    } trailing: {
                        Circle().fill(Palette.accent).frame(width: 8, height: 8)
                    }
                }
            }
        } else if let account = model.account {
            if account.managesLocalVaults {
                MenuRow(symbol: "plus", title: "New vault\u{2026}") { open(.newLocalVault, account) }
            }
            MenuRow(symbol: "icloud", title: "Sign in to sync\u{2026}", subtitle: "Share vaults with your team") {
                model.overlay = nil
                Task { await account.chooseSignIn() }
            }
        } else {
            MenuRow(symbol: "plus", title: "New shared vault\u{2026}", subtitle: "Available with sync", isDisabled: true) {}
        }
    }

    private var divider: some View {
        Rectangle().fill(Palette.divider).frame(height: 1).padding(.vertical, 4)
    }

    private func subtitle(_ vault: Vault) -> String {
        guard vault.kind == .shared else { return "Only you" }
        if model.account?.managesLocalVaults == true { return "On this Mac" }
        guard let account = model.account, account.isReady else { return "Shared vault" }
        if let status = account.status(of: vault.id), let line = AccountCopy.status(status), status.phase != .syncing {
            return line
        }
        if let count = account.vaultInfo[vault.id]?.memberCount {
            return count == 1 ? "Shared \u{00B7} only you so far" : "Shared \u{00B7} \(count) members"
        }
        return "Shared vault"
    }

    private func openInvitations(_ account: AccountModel) -> [APIInvitation] {
        let open: Set<APIInvitationStatus> = [.pending, .accepted, .responded, .revealed]
        return account.invites.incoming.filter { open.contains($0.status) }
    }

    private func openMembers(_ vault: VaultID, _ account: AccountModel) {
        open(.members(vault), account)
    }

    private func open(_ modal: SharingUI.Modal, _ account: AccountModel) {
        model.overlay = nil
        model.sharing.open(modal, account: account)
    }

    private func requestDelete(_ vault: Vault, _ account: AccountModel) {
        model.overlay = nil
        model.confirm = ConfirmRequest(
            title: "Delete vault",
            message: "\(vault.name) and every host, group and key in it will be deleted from this Mac. This cannot be undone.",
            item: .init(symbol: "shield.lefthalf.filled", fill: Palette.tileGroup, title: vault.name),
            confirmTitle: "Delete"
        ) { [account] in
            await account.deleteLocalVault(vault.id)
        }
    }
}
