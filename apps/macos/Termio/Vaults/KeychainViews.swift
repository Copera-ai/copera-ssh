import SwiftUI
import TermioCore

/// Keychain toolbar: `New key` split button; view and sort at the right.
struct KeychainToolbar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            SplitButton(title: "New key", menu: .newKeyMenu) { model.openNewKey() }
            Spacer()
            ViewAndSortControls()
        }
        .padding(.leading, 13)
        .padding(.trailing, 14)
        .frame(height: Metrics.toolbarOnlyHeight)
        .background(Palette.surface)
    }
}

struct KeychainContent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let keys = HostQuery.sorted(Array(model.snapshot.keys.values), by: model.sort)
        if keys.isEmpty {
            EmptyStateView(
                symbol: "key.fill", title: "Add credentials",
                message: "Keep private keys in the vault and use them on any host."
            ) {
                Button("New key") { model.openNewKey() }
                    .buttonStyle(AppButtonStyle(kind: .primary))
                    .padding(.top, 22)
            }
            .padding(.bottom, 60)
        } else {
            CardSection(title: "Keys", items: keys) { key, width in
                ItemCard(
                    symbol: "key.fill", tileFill: Palette.tileKey, title: key.label,
                    subtitle: "Type \(key.typeDisplayName)",
                    isSelected: model.isPanelOpen && model.selection == key.id,
                    onEdit: { model.openDetails(.key(key.id)) },
                    onTap: { if model.isPanelOpen { model.openDetails(.key(key.id)) } },
                    onDoubleTap: { model.openDetails(.key(key.id)) }
                )
                .contextMenu { KeyContextMenu(key: key) }
                .frame(width: width)
            }
        }
    }
}

/// Known Hosts toolbar: one Import button; view and sort at the right.
struct KnownHostsToolbar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            Button {
                model.seams.keyForms.importKnownHosts(vault: model.store.currentVaultID, store: model.store)
            } label: {
                Label("Import", systemImage: "square.and.arrow.down").labelStyle(.titleAndIcon)
            }
            .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight))
            .help("Import hosts from ~/.ssh/known_hosts (shows them first)")
            Spacer()
            ViewAndSortControls()
        }
        .padding(.leading, 13)
        .padding(.trailing, 14)
        .frame(height: Metrics.toolbarOnlyHeight)
        .background(Palette.surface)
        .modifier(KnownHostsImportBridge())
    }
}

struct KnownHostsContent: View {
    @Environment(AppModel.self) private var model

    static func tooltip(_ entry: KnownHost) -> String {
        let fingerprint = KeyImport.fingerprint(ofPublicKey: "\(entry.keyType) \(entry.publicKey)") ?? ""
        return "\(entry.keyType) \(fingerprint)"
    }

    var body: some View {
        let entries = HostQuery.sorted(Array(model.snapshot.knownHosts.values), by: model.sort)
        if entries.isEmpty {
            EmptyStateView(
                symbol: "touchid", title: "No known hosts yet",
                message: "Host keys you trust while connecting are kept here."
            )
            .padding(.bottom, 60)
        } else {
            CardSection(title: "Known Hosts", items: entries) { entry, width in
                ItemCard(
                    symbol: "touchid", tileFill: Palette.tileKey, title: entry.displayName,
                    subtitle: nil, showsPencil: false
                )
                .contextMenu { KnownHostContextMenu(knownHost: entry) }
                .help(Self.tooltip(entry))
                .frame(width: width)
            }
        }
    }
}

/// One titled grid section filling the scroll area (Keychain, Known Hosts).
struct CardSection<Item: Identifiable, Card: View>: View {
    @Environment(AppModel.self) private var model
    let title: String
    let items: [Item]
    @ViewBuilder let card: (Item, CGFloat?) -> Card

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    SectionTitle(text: title).padding(.leading, 1).frame(height: 24)
                    CardGrid(
                        items: items, singleColumn: model.gridMode == .list,
                        width: proxy.size.width - 2 * Metrics.contentPadding
                    ) { item in
                        card(item, nil)
                    }
                }
                .padding(.horizontal, Metrics.contentPadding)
                .padding(.top, 30)
                .padding(.bottom, 30)
            }
        }
        .background(Palette.base)
    }
}
