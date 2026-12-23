import SwiftUI
import SyncKit
import TermioCore

/// Local changes that are not in a vault and are not sent by themselves (docs/E2E-vaults.md §9.3):
/// send them again, copy them to another vault, or discard them.
struct OrphanedChangesSheet: View {
    let account: AccountModel
    let vault: VaultID
    @Environment(AppModel.self) private var model
    @State private var destination: VaultID?
    /// Changes ticked to take the place of a newer version.
    @State private var replacing: Set<OrphanedChange.ID> = []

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
                SharingText(HeldCopy.explanation(orphan))
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(orphan.changes) { change in row(change, in: orphan) }
                    }
                }
                .frame(maxHeight: 280)
                .fixedSize(horizontal: false, vertical: true)
                if HeldCopy.hasSeveralPerItem(orphan) {
                    Text(HeldCopy.onePerItem).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
                Button("Discard all") { requestDiscard(orphan) }.buttonStyle(AppButtonStyle(kind: .ghost))
                Spacer()
                Button("Later", action: close)
                    .buttonStyle(AppButtonStyle(kind: .secondary))
                    .keyboardShortcut(.cancelAction)
                Button("Copy") { copy(orphan) }
                    .buttonStyle(AppButtonStyle(kind: orphan.canSend ? .secondary : .primary))
                    .disabled(destination == nil || orphan.items.isEmpty || account.busy)
                if orphan.canSend {
                    Button(HeldCopy.sendTitle(orphan)) { send(orphan) }
                        .buttonStyle(AppButtonStyle(kind: .primary))
                        .keyboardShortcut(.defaultAction)
                        .disabled(account.busy || !orphan.changes.contains { !$0.hasChangedSince || replacing.contains($0.id) })
                }
            }
            .onAppear { if destination == nil { destination = destinations.first?.id } }
        } else {
            Color.clear.onAppear { close() }
        }
    }

    private func row(_ change: OrphanedChange, in orphan: OrphanedChanges) -> some View {
        let shown = change.item.map(SharingCopy.describe)
            ?? (title: "Item that can't be shown", symbol: "questionmark", fill: Palette.tileNeutral)
        return HStack(spacing: 12) {
            IconTile(symbol: shown.symbol, fill: shown.fill, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(shown.title).font(Typo.cardTitle).foregroundStyle(.white).lineLimit(1)
                Text(HeldCopy.detail(change)).font(Typo.cardSubtitle).foregroundStyle(Palette.textSecondary).lineLimit(1)
                if change.hasChangedSince, orphan.canSend {
                    Toggle("Replace the current version", isOn: replaces(change))
                        .toggleStyle(.checkbox)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.warning)
                        .help("This item was changed in the vault since. Without this, the change goes on waiting.")
                }
            }
            Spacer(minLength: 0)
            IconButton(symbol: "trash", tint: Palette.dangerText, help: "Discard this change") {
                requestDiscard(orphan, only: change, title: shown.title)
            }
            .disabled(account.busy)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.card))
    }

    private func replaces(_ change: OrphanedChange) -> Binding<Bool> {
        Binding(get: { replacing.contains(change.id) }, set: { isOn in
            if isOn { replacing.insert(change.id) } else { replacing.remove(change.id) }
        })
    }

    private func send(_ orphan: OrphanedChanges) {
        let chosen = replacing
        replacing = [] // What stays in the list is asked about again.
        Task { await account.sendOrphanedChanges(of: orphan.vault.id, replacing: chosen) }
    }

    private func copy(_ orphan: OrphanedChanges) {
        guard let destination else { return }
        Task { await account.copyOrphanedChanges(of: orphan.vault.id, to: destination, changes: Set(orphan.changes.map(\.id))) }
    }

    /// One change, or all of them. The sheet closes by itself when nothing is left.
    private func requestDiscard(_ orphan: OrphanedChanges, only change: OrphanedChange? = nil, title: String? = nil) {
        let what = title.map { "The change to \($0)" } ?? HeldCopy.changes(orphan.changes.count)
        model.confirm = ConfirmRequest(
            title: change == nil ? "Discard changes" : "Discard change",
            message: "\(what) for \(orphan.vault.name) will be deleted from this Mac. This cannot be undone.",
            confirmTitle: "Discard"
        ) { [account] in
            await account.discardOrphanedChanges(of: orphan.vault.id, changes: Set((change.map { [$0] } ?? orphan.changes).map(\.id)))
        }
    }

    private func close() { model.sharing.modal = nil }
}
