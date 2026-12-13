import SwiftUI
import TermioCore

/// Docked right panel (340 pt): header with title, save indicator, `...` and collapse; scrollable
/// body of cards; sticky footer. Sub-panels replace the content and show a back arrow.
struct DetailsPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if let sub = model.subPanels.last {
                SubPanelView(panel: sub)
            } else if let target = model.details {
                content(for: target)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Palette.base)
        .overlay(alignment: .leading) { Rectangle().fill(Palette.divider).frame(width: 1) }
    }

    @ViewBuilder
    private func content(for target: DetailsTarget) -> some View {
        switch target {
        case let .host(id):
            HostDetailsForm(id: id, parent: nil).id(id)
        case let .newHost(id, parent):
            HostDetailsForm(id: id, parent: parent).id(id)
        case let .group(id):
            GroupDetailsForm(id: id, parent: nil).id(id)
        case let .newGroup(id, parent):
            GroupDetailsForm(id: id, parent: parent).id(id)
        case let .key(id):
            KeyDetailsForm(id: id).id(id)
        case .newKey:
            PanelScaffold(title: "New Key", subtitle: "\(model.store.snapshot.vault.name) vault", itemID: nil) {
                model.seams.keyForms.newKeyForm(vault: model.store.currentVaultID, store: model.store) { id in
                    model.openDetails(.key(id))
                }
            } menu: {
                EmptyView()
            }
        }
    }
}

/// Header + scrolling body + optional footer, shared by every panel.
struct PanelScaffold<Body: View, MenuItems: View, Footer: View>: View {
    @Environment(AppModel.self) private var model
    var title: String
    var subtitle: String?
    var itemID: ItemID?
    var onBack: (() -> Void)?
    @ViewBuilder var content: () -> Body
    @ViewBuilder var menu: () -> MenuItems
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 16) {
                        Color.clear.frame(height: 0).id("top")
                        content()
                        // Room for the sticky footer; the anchor sits below it.
                        Color.clear.frame(height: Footer.self == EmptyView.self ? 8 : 64).id("bottom")
                    }
                    .padding(.horizontal, Metrics.panelMargin)
                    .padding(.top, 16)
                    .padding(.bottom, 16)
                }
                .scrollIndicators(.automatic)
                .onChange(of: model.panelScrollRequest) {
                    guard let target = model.panelScrollRequest else { return }
                    withAnimation { proxy.scrollTo(target, anchor: target == "top" ? .top : .bottom) }
                    model.panelScrollRequest = nil
                }
            }
            .overlay(alignment: .bottom) {
                if Footer.self != EmptyView.self {
                    footer()
                        .padding(.horizontal, Metrics.panelMargin)
                        .padding(.top, 12)
                        .padding(.bottom, 19)
                        .background(
                            LinearGradient(colors: [Palette.base.opacity(0), Palette.base], startPoint: .top, endPoint: .center)
                        )
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if let onBack {
                IconButton(symbol: "arrow.left", size: 28, symbolSize: 14, help: "Back", action: onBack)
                    .padding(.leading, -6)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Typo.panelTitle).foregroundStyle(.white).lineLimit(1)
                if let subtitle { Text(subtitle).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1) }
            }
            Spacer(minLength: 4)
            if let itemID { SaveIndicator(status: model.store.saveStatus[itemID] ?? .idle) }
            if MenuItems.self != EmptyView.self {
                Menu { menu() } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More")
            }
            IconButton(symbol: "arrow.right.to.line", size: 28, symbolSize: 14, help: "Close panel") { model.closePanel() }
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(height: Metrics.panelHeaderHeight)
        .background(Palette.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.divider).frame(height: 1) }
    }
}

extension PanelScaffold where Footer == EmptyView {
    init(
        title: String, subtitle: String? = nil, itemID: ItemID?, onBack: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Body, @ViewBuilder menu: @escaping () -> MenuItems
    ) {
        self.init(title: title, subtitle: subtitle, itemID: itemID, onBack: onBack, content: content, menu: menu) {
            EmptyView()
        }
    }
}

/// Spinner while an auto-save is in flight, then a check mark.
struct SaveIndicator: View {
    let status: SaveStatus

    var body: some View {
        Group {
            switch status {
            case .idle: EmptyView()
            case .saving: ProgressView().controlSize(.small).scaleEffect(0.75)
            case .saved:
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.textSecondary)
            }
        }
        .frame(width: 18, height: 18)
        .animation(.fade, value: status)
    }
}

/// Vault selector at the top of host and group panels. Picking another vault moves the item.
struct VaultSelectorCard: View {
    @Environment(AppModel.self) private var model
    var itemID: ItemID?

    var body: some View {
        Menu {
            ForEach(model.store.vaults) { vault in
                Button {
                    guard vault.id != model.store.currentVaultID, let itemID else { return }
                    model.requestTransfer([itemID], to: vault, mode: .move)
                } label: {
                    if vault.id == model.store.currentVaultID {
                        Label(vault.name, systemImage: "checkmark")
                    } else {
                        Text(vault.name)
                    }
                }
                .disabled(itemID == nil && vault.id != model.store.currentVaultID)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "shield.lefthalf.filled").font(.system(size: 15, weight: .semibold))
                Text(model.store.snapshot.vault.name).font(Typo.body)
                Spacer()
                Image(systemName: "chevron.down").font(.system(size: 12, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .frame(height: 70)
            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.surface))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }
}
