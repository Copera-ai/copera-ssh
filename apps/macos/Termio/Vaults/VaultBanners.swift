import SwiftUI
import SyncKit
import TermioCore

/// Banners above the vault content: key rotation due (owner), key / role states of the current
/// vault, refused changes for any vault, and the last failed save (dismissible).
struct VaultBanners: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let banners = VStack(spacing: 8) {
            if let account = model.account, account.isReady { accountBanners(account) }
            saveNotice
        }
        banners
            .padding(.horizontal, Metrics.contentPadding)
            .padding(.top, hasContent ? 14 : 0)
    }

    private var vault: VaultID { model.store.currentVaultID }

    private var hasContent: Bool {
        if model.store.lastError != nil { return true }
        guard let account = model.account, account.isReady else { return false }
        return account.needsRotation(vault) || statusBanner(account) != nil || !account.orphaned.isEmpty
    }

    @ViewBuilder
    private func accountBanners(_ account: AccountModel) -> some View {
        if account.needsRotation(vault), account.status(of: vault)?.phase != .rotating {
            SharingBanner(
                symbol: "key.horizontal.fill", tone: .warning, title: "Members changed",
                message: "Rotate the vault key so removed people can't read new changes."
            ) {
                Button("Rotate now") { Task { await account.rotateNow(vault) } }
                    .buttonStyle(AppButtonStyle(kind: .primary, height: Metrics.smallButtonHeight))
                    .disabled(account.busy)
            }
        }
        if let banner = statusBanner(account) {
            SharingBanner(symbol: banner.symbol, tone: banner.tone, title: banner.title, message: banner.message)
        }
        ForEach(account.orphaned) { orphan in
            SharingBanner(
                symbol: "tray.and.arrow.up.fill", tone: .warning,
                title: "\(SharingCopy.changes(orphan.items.count)) could not be saved to \(orphan.vault.name)",
                message: orphan.lostAccess ? "You no longer have access to that vault." : "You can only view that vault."
            ) {
                Button("Review\u{2026}") { model.sharing.open(.orphaned(orphan.vault.id), account: account) }
                    .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight))
            }
        }
    }

    private struct StatusBanner {
        var symbol: String
        var tone: BannerTone
        var title: String
        var message: String?
    }

    private func statusBanner(_ account: AccountModel) -> StatusBanner? {
        let status = account.status(of: vault)
        switch status?.phase {
        case .waitingForKey:
            return StatusBanner(
                symbol: "key.slash", tone: .info, title: "Waiting for new key",
                message: "This vault was re-keyed. You see the last synced items; changes are paused until this Mac receives the new key."
            )
        case .waitingForVerification:
            return StatusBanner(
                symbol: "person.badge.shield.checkmark", tone: .warning, title: "Waiting for verification",
                message: "The owner's key could not be verified on this account. Ask the owner to remove you and invite you again."
            )
        case .keyRolledBack:
            return StatusBanner(
                symbol: "exclamationmark.shield.fill", tone: .danger, title: "This vault's key was rolled back by the server",
                message: "The vault is read-only to protect it. Tell the vault owner."
            )
        case let .error(message):
            return StatusBanner(symbol: "exclamationmark.triangle.fill", tone: .warning, title: "This vault could not sync", message: message)
        default:
            break
        }
        let viewer = account.vaultInfo[vault]?.me.role == .viewer
        if viewer || status?.readOnly == true {
            return StatusBanner(
                symbol: "eye.fill", tone: .info, title: "You can only view this vault",
                message: "You can connect to its hosts. Ask the owner if you need to change something."
            )
        }
        return nil
    }

    @ViewBuilder private var saveNotice: some View {
        if let error = model.store.lastError {
            SharingBanner(
                symbol: "exclamationmark.circle.fill", tone: .danger, title: "That change was not saved",
                message: error
            ) {
                model.store.lastError = nil
            }
        }
    }
}
