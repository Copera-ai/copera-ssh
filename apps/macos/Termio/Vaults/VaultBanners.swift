import SwiftUI
import SyncKit
import TermioCore

/// Banners above the vault content: key rotation due (owner, manager), key / role states of the current
/// vault, items of it that do not open, refused changes for any vault, the recovery key, and the last failed save (dismissible).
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
            || !unreadable(account).isEmpty || account.recoveryKeyNotice != nil
            || account.moveProblem != nil
    }

    @ViewBuilder
    private func accountBanners(_ account: AccountModel) -> some View {
        if account.needsRotation(vault), account.status(of: vault)?.phase != .rotating {
            SharingBanner(
                symbol: "key.horizontal.fill", tone: .warning, title: "Members changed",
                message: "Rotate the vault key so people who lost access can't read new changes."
            ) {
                Button("Rotate now") { Task { await account.rotateNow(vault) } }
                    .buttonStyle(AppButtonStyle(kind: .primary, height: Metrics.smallButtonHeight))
                    .disabled(account.busy)
            }
        }
        if let banner = statusBanner(account) {
            SharingBanner(symbol: banner.symbol, tone: banner.tone, title: banner.title, message: banner.message) {
                if banner.spinner { ProgressView().controlSize(.small) }
                if let userId = banner.verifyUserId {
                    Button("Verify\u{2026}") { Task { await account.startVerification(with: userId, in: vault) } }
                        .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight))
                        .disabled(account.busy)
                }
            }
        }
        recoveryBanner(account)
        unreadableBanner(account)
        if let problem = account.moveProblem {
            SharingBanner(
                symbol: "tray.and.arrow.up.fill", tone: .warning,
                title: HeldCopy.moveTitle(problem), message: HeldCopy.moveMessage(problem)
            ) {
                if let alternative = HeldCopy.moveAlternative(problem) {
                    Button(alternative) { Task { await account.retryLocalMove(isThere: true) } }
                        .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight))
                        .disabled(account.busy)
                }
                Button(HeldCopy.moveButton(problem)) { Task { await account.retryLocalMove() } }
                    .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight))
                    .disabled(account.busy)
            }
        }
        ForEach(account.orphaned) { orphan in
            SharingBanner(
                symbol: "tray.and.arrow.up.fill", tone: .warning,
                title: HeldCopy.bannerTitle(orphan), message: HeldCopy.bannerMessage(orphan)
            ) {
                Button("Review\u{2026}") { model.sharing.open(.orphaned(orphan.vault.id), account: account) }
                    .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight))
            }
        }
    }

    private func unreadable(_ account: AccountModel) -> [UnreadableItem] { account.unreadable[vault] ?? [] }

    @ViewBuilder
    private func unreadableBanner(_ account: AccountModel) -> some View {
        let count = unreadable(account).count
        if count > 0 {
            SharingBanner(
                symbol: "doc.badge.ellipsis", tone: .warning,
                title: HeldCopy.unreadableTitle(count, in: account.vaultName(vault)),
                message: "The rest of the vault goes on syncing."
            ) {
                Button("Review\u{2026}") { model.sharing.open(.unreadable(vault), account: account) }
                    .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight))
            }
        }
    }

    @ViewBuilder
    private func recoveryBanner(_ account: AccountModel) -> some View {
        if let notice = account.recoveryKeyNotice {
            SharingBanner(
                symbol: "key.horizontal.fill", tone: notice == .newKeyWorks || notice == .previousKeyWorks ? .info : .warning,
                title: HeldCopy.recoveryTitle(notice), message: HeldCopy.recoveryMessage(notice)
            ) {
                if notice != .unconfirmed {
                    Button("OK") { Task { await account.acknowledgeRecoveryKeyNotice() } }
                        .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight))
                }
            }
        }
    }

    private struct StatusBanner {
        var symbol: String
        var tone: BannerTone
        var title: String
        var message: String?
        /// "Verify…" with this member (the granter whose key changed).
        var verifyUserId: String?
        var spinner = false
    }

    private func statusBanner(_ account: AccountModel) -> StatusBanner? {
        let status = account.status(of: vault)
        switch status?.phase {
        case .waitingForKey:
            return StatusBanner(
                symbol: "key.slash", tone: .info, title: "Waiting for new key",
                message: "This vault was re-keyed. You see the last synced items; changes are paused until this Mac receives the new key."
            )
        case .waitingForAccess:
            return StatusBanner(
                symbol: "hourglass", tone: .info, title: "Waiting for access",
                message: "An owner or manager of \(account.vaultName(vault)) needs to open \(AppBrand.displayName()) "
                    + "to give you access."
            )
        case let .granterKeyChanged(userId):
            let name = account.memberName(userId, in: vault)
            return StatusBanner(
                symbol: "exclamationmark.shield.fill", tone: .danger,
                title: "\(name ?? "The person who gave you access")'s security key changed",
                message: "This vault stays closed on this Mac. Compare security codes with \(name ?? "them") to trust "
                    + "the new key, or ask another owner or manager.",
                verifyUserId: userId
            )
        case .rotating:
            return StatusBanner(
                symbol: "arrow.triangle.2.circlepath", tone: .info, title: "Rotating keys\u{2026}",
                message: "Re-encrypting this vault for its current members.", spinner: true
            )
        case .keyRolledBack:
            return StatusBanner(
                symbol: "exclamationmark.shield.fill", tone: .danger, title: "This vault's key was rolled back by the server",
                message: "The vault is read-only to protect it. Tell the vault owner or a manager."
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
                message: "You can connect to its hosts. Ask an owner or manager if you need to change something."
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
