import SwiftUI
import SyncKit
import TermioCore

/// Changes that could not be saved to a vault (access lost, or viewer): copy them to a vault
/// this user can write to, or discard them.
struct OrphanedChangesSheet: View {
    let account: AccountModel
    let vault: VaultID
    @Environment(AppModel.self) private var model
    @State private var destination: VaultID?

    private var orphan: OrphanedChanges? { account.orphaned.first { $0.vault.id == vault } }

    /// Vaults that accept writes, other than the refused one.
    private var destinations: [Vault] {
        model.store.vaults.filter { candidate in
            candidate.id != vault
                && account.statuses[candidate.id]?.readOnly != true
                && account.vaultInfo[candidate.id]?.me.role != .viewer
        }
    }

    var body: some View {
        if let orphan {
            SharingModalCard(title: "Unsaved changes", width: 540, onClose: close) {
                SharingText(explanation(orphan))
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(orphan.items, id: \.id) { item in row(item) }
                    }
                }
                .frame(maxHeight: 280)
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Metrics.fieldGap) {
                    Text("Copy to").font(Typo.bodyMedium).foregroundStyle(.white)
                    Picker("", selection: $destination) {
                        ForEach(destinations) { vault in Text(vault.name).tag(Optional(vault.id)) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 240)
                    .disabled(destinations.isEmpty)
                }
                if destinations.isEmpty {
                    Text("No other vault you can edit.").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                }
                SharingErrorText(account: account)
            } footer: {
                Button("Discard") { requestDiscard(orphan) }.buttonStyle(AppButtonStyle(kind: .ghost))
                Spacer()
                Button("Later", action: close)
                    .buttonStyle(AppButtonStyle(kind: .secondary))
                    .keyboardShortcut(.cancelAction)
                Button("Copy") { copy(orphan) }
                    .buttonStyle(AppButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(destination == nil || account.busy)
            }
            .onAppear { if destination == nil { destination = destinations.first?.id } }
        } else {
            Color.clear.onAppear { close() }
        }
    }

    private func explanation(_ orphan: OrphanedChanges) -> String {
        let count = SharingCopy.changes(orphan.items.count)
        return orphan.lostAccess
            ? "You no longer have access to \(orphan.vault.name). \(count) made on this Mac never reached it."
            : "You can only view \(orphan.vault.name), so \(count) made on this Mac were not saved there."
    }

    private func row(_ item: VaultItem) -> some View {
        let shown = SharingCopy.describe(item)
        return HStack(spacing: 12) {
            IconTile(symbol: shown.symbol, fill: shown.fill, size: 32)
            Text(shown.title).font(Typo.cardTitle).foregroundStyle(.white).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.card))
    }

    private func copy(_ orphan: OrphanedChanges) {
        guard let destination else { return }
        Task {
            await account.copyOrphanedChanges(of: orphan.vault.id, to: destination)
            if account.error == nil { close() }
        }
    }

    private func requestDiscard(_ orphan: OrphanedChanges) {
        model.confirm = ConfirmRequest(
            title: "Discard changes",
            message: "\(SharingCopy.changes(orphan.items.count)) for \(orphan.vault.name) will be deleted from this Mac. This cannot be undone.",
            confirmTitle: "Discard"
        ) { [account, model] in
            await account.discardOrphanedChanges(of: orphan.vault.id)
            if account.error == nil { model.sharing.modal = nil }
        }
    }

    private func close() { model.sharing.modal = nil }
}
