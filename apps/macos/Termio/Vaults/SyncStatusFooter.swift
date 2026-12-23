import SwiftUI
import SyncKit

/// Bottom of the sidebar: the current vault's sync line and a sync-now button, or the Local only
/// note with a way to sign in.
struct SyncStatusFooter: View {
    let account: AccountModel
    @Environment(AppModel.self) private var model
    @State private var syncing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Rectangle().fill(Palette.divider).frame(height: 1).padding(.bottom, 4)
            if account.isReady { syncedLine } else { localLine }
        }
        .padding(.bottom, 12)
    }

    private var status: VaultSyncStatus? { account.status(of: model.store.currentVaultID) }

    private var syncedLine: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 16, height: 16)
            Text(status.map { AccountCopy.status($0) ?? "Synced" } ?? "Syncing\u{2026}")
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button { sync() } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .rotationEffect(.degrees(syncing ? 360 : 0))
                    .animation(syncing ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default, value: syncing)
                    .frame(width: 22, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(syncing)
            .help("Sync now")
        }
        .padding(.horizontal, 6)
    }

    private var localLine: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Local only \u{2014} not synced", systemImage: "icloud.slash")
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
            if account.isConfigured {
                Button("Sign in to sync") { Task { await account.chooseSignIn() } }
                    .buttonStyle(.plain)
                    .font(Typo.caption.weight(.semibold))
                    .foregroundStyle(Palette.link)
                    .linkCursor()
            }
        }
        .padding(.horizontal, 6)
    }

    /// Refused changes or items that do not open: the vault is not "synced" until someone decides.
    private var needsPerson: Bool { (status?.refusedChanges ?? 0) > 0 || (status?.unreadableItems ?? 0) > 0 }

    private var symbol: String {
        switch status?.phase {
        case .synced where needsPerson: "exclamationmark.triangle.fill"
        case .synced: status?.isFullySynced == true ? "checkmark.icloud" : "arrow.up.circle"
        case .none, .syncing, .rotating: "arrow.triangle.2.circlepath"
        case .offline: "icloud.slash"
        case .waitingForKey, .waitingForAccess: "key.slash"
        case .keyRolledBack, .granterKeyChanged, .error: "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch status?.phase {
        case .synced: needsPerson ? Palette.warning : Palette.success
        case .none, .syncing, .rotating, .offline: Palette.textSecondary
        case .waitingForKey, .waitingForAccess: Palette.accentHover
        case .keyRolledBack, .granterKeyChanged, .error: Palette.warning
        }
    }

    private func sync() {
        syncing = true
        Task {
            await account.syncNow()
            syncing = false
        }
    }
}
