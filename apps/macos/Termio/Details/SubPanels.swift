import SwiftUI
import TermioCore

/// Pickers that replace the panel content (back arrow returns to the host or group).
struct SubPanelView: View {
    @Environment(AppModel.self) private var model
    let panel: SubPanel

    var body: some View {
        switch panel {
        case .keyPicker:
            PanelScaffold(title: "Select Key", subtitle: vaultSubtitle, itemID: nil, onBack: model.popSubPanel) {
                KeyPickerList()
            } menu: {
                EmptyView()
            }
        case .themePicker:
            PanelScaffold(title: "Select Color Theme", itemID: nil, onBack: model.popSubPanel) {
                ThemePickerList()
            } menu: {
                EmptyView()
            }
        case .newKey:
            PanelScaffold(title: "New Key", subtitle: vaultSubtitle, itemID: nil, onBack: model.popSubPanel) {
                model.seams.keyForms.newKeyForm(vault: model.store.currentVaultID, store: model.store) { keyID in
                    model.popSubPanel()
                    model.popSubPanel()
                    model.assignKey(keyID)
                }
            } menu: {
                EmptyView()
            }
        }
    }

    private var vaultSubtitle: String { "\(model.snapshot.vault.name) vault" }
}

private struct KeyPickerList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let keys = HostQuery.sorted(Array(model.snapshot.keys.values), by: .nameAscending)
        let current = model.editedKeyID
        VStack(spacing: 2) {
            MenuRow(symbol: "plus", title: "New key", tint: Palette.link) { model.pushSubPanel(.newKey) }
            if !keys.isEmpty {
                Rectangle().fill(Palette.divider).frame(height: 1).padding(.vertical, 6)
            }
            ForEach(keys) { key in
                PickerListRow(
                    isSelected: key.id == current,
                    leading: { IconTile(symbol: "key.fill", fill: Palette.tileKey, size: 36) },
                    title: key.label, subtitle: "Type \(key.typeDisplayName)",
                    action: {
                        model.assignKey(key.id)
                        model.popSubPanel()
                    }
                )
            }
            if keys.isEmpty {
                Text("No keys in this vault yet.")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .padding(.top, 12)
            }
        }
    }
}

private struct ThemePickerList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let current = model.detailsHost?.terminalTheme ?? TerminalTheme.defaultID
        VStack(spacing: 4) {
            ForEach(TerminalTheme.catalog) { theme in
                PickerListRow(
                    isSelected: theme.id == current,
                    leading: { ThemeThumbnail(theme: theme, showsPalette: theme.id == current) },
                    title: theme.name, subtitle: theme.isDark ? "Dark" : "Light",
                    action: { pick(theme) }
                )
            }
        }
    }
}

extension ThemePickerList {
    fileprivate func pick(_ theme: TerminalTheme) {
        guard var host = model.detailsHost else { return }
        host.terminalTheme = theme.id == TerminalTheme.defaultID ? nil : theme.id
        model.store.update(.host(host))
        model.popSubPanel()
    }
}

/// A selectable row in a sub-panel list: thumbnail or tile, title (blue when selected), subtitle.
struct PickerListRow<Leading: View>: View {
    let isSelected: Bool
    @ViewBuilder let leading: () -> Leading
    let title: String
    let subtitle: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                leading()
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(Typo.bodyMedium).foregroundStyle(isSelected ? Palette.link : .white)
                    if let subtitle {
                        Text(subtitle).font(Typo.caption).foregroundStyle(isSelected ? Palette.link : Palette.textSecondary)
                    }
                }
                Spacer()
                if isSelected { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.link) }
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .fill(isSelected || hovering ? Palette.surface : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

extension AppModel {
    /// The key set on the host or group the panel edits.
    var editedKeyID: ItemID? {
        if let host = detailsHost { return host.keyID }
        if let group = detailsGroup { return group.keyID }
        return nil
    }

    func assignKey(_ keyID: ItemID?) {
        if var host = detailsHost {
            host.keyID = keyID
            store.update(.host(host))
        } else if var group = detailsGroup {
            group.keyID = keyID
            store.update(.group(group))
        }
    }
}
