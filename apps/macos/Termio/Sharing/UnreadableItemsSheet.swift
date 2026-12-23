import SwiftUI
import SyncKit
import TermioCore

/// Items of a vault that do not open on this Mac (docs/E2E-vaults.md §8.4): restore the last
/// version that did, or delete them, each after a confirmation.
struct UnreadableItemsSheet: View {
    let account: AccountModel
    let vault: VaultID
    @Environment(AppModel.self) private var model

    private var items: [UnreadableItem] { account.unreadable[vault] ?? [] }
    private var canWrite: Bool { account.statuses[vault]?.readOnly != true }

    var body: some View {
        if items.isEmpty {
            Color.clear.onAppear { close() }
        } else {
            SharingModalCard(title: HeldCopy.unreadableTitle(items.count, in: account.vaultName(vault)), width: 560, onClose: close) {
                SharingText(HeldCopy.unreadableExplanation)
                if !canWrite { SharingText("Ask someone who can edit this vault to restore or delete them.") }
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(items) { item in row(item) }
                    }
                }
                .frame(maxHeight: 300)
                .fixedSize(horizontal: false, vertical: true)
                SharingErrorText(account: account)
            } footer: {
                Spacer()
                Button("Done", action: close)
                    .buttonStyle(AppButtonStyle(kind: .primary))
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func row(_ item: UnreadableItem) -> some View {
        let shown = Self.describe(item)
        return HStack(spacing: 12) {
            IconTile(symbol: shown.symbol, fill: shown.fill, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(shown.title).font(Typo.cardTitle).foregroundStyle(.white).lineLimit(1)
                Text(item.lastReadable == nil ? "Never opened on this Mac" : "Showing the last readable version")
                    .font(Typo.cardSubtitle).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if canWrite {
                if item.lastReadable != nil {
                    Button("Restore\u{2026}") { requestRestore(item) }
                        .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight))
                        .help("Restore the last readable version")
                }
                IconButton(symbol: "trash", tint: Palette.dangerText, help: "Delete") { requestDelete(item) }
            }
        }
        .disabled(account.busy)
        .padding(.horizontal, 12)
        .frame(height: 54)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.card))
    }

    private static func describe(_ item: UnreadableItem) -> (title: String, symbol: String, fill: Color) {
        item.lastReadable.map(SharingCopy.describe) ?? (title: "Unreadable item", symbol: "questionmark", fill: Palette.tileNeutral)
    }

    private func requestRestore(_ item: UnreadableItem) {
        let shown = Self.describe(item)
        model.confirm = ConfirmRequest(
            title: "Restore the last readable version",
            message: "It replaces the version in \(account.vaultName(vault)) that this Mac can't read, for everyone in the vault.",
            item: .init(symbol: shown.symbol, fill: shown.fill, title: shown.title, subtitle: nil),
            confirmTitle: "Restore", confirmKind: .primary
        ) { [account, vault] in await account.restoreUnreadableItem(item.id, in: vault) }
    }

    private func requestDelete(_ item: UnreadableItem) {
        let shown = Self.describe(item)
        model.confirm = ConfirmRequest(
            title: "Delete unreadable item",
            message: "It is deleted from \(account.vaultName(vault)) for everyone in the vault. This cannot be undone.",
            item: .init(symbol: shown.symbol, fill: shown.fill, title: shown.title, subtitle: nil), confirmTitle: "Delete"
        ) { [account, vault] in await account.deleteUnreadableItem(item.id, in: vault) }
    }

    private func close() { model.sharing.modal = nil }
}
