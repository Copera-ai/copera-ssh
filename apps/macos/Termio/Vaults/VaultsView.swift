import SwiftUI
import TermioCore

/// Vaults tab: sidebar | header strip + content | optional details panel (pushes the content).
struct VaultsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            Sidebar()
            VStack(spacing: 0) {
                switch model.section {
                case .hosts:
                    HostsHeaderStrip().zIndex(1)
                    VaultBanners()
                    HostsContent()
                case .keychain:
                    KeychainToolbar().zIndex(1)
                    VaultBanners()
                    KeychainContent()
                case .knownHosts:
                    KnownHostsToolbar().zIndex(1)
                    VaultBanners()
                    KnownHostsContent()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.base)
            if model.isPanelOpen {
                DetailsPanel()
                    .frame(width: Metrics.panelWidth)
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.panelSlide, value: model.isPanelOpen)
    }
}

/// Left navigation: Hosts, Keychain, Known Hosts (v1 entries only).
struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: Metrics.sidebarItemPitch - Metrics.sidebarItemHeight) {
            ForEach(VaultSection.allCases) { section in
                SidebarItem(section: section, isSelected: model.section == section) {
                    model.showSection(section)
                }
            }
            Spacer()
            if let account = model.account { SyncStatusFooter(account: account) }
        }
        .padding(.horizontal, Metrics.sidebarInset)
        .padding(.top, 11)
        .frame(width: Metrics.sidebarWidth)
        .frame(maxHeight: .infinity)
        .background(Palette.surface)
        .overlay(alignment: .trailing) { Rectangle().fill(Palette.sidebarBorder).frame(width: 1) }
    }
}

private struct SidebarItem: View {
    let section: VaultSection
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                Image(systemName: section.symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 34, alignment: .center)
                Text(section.title).font(Typo.bodyMedium)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .frame(height: Metrics.sidebarItemHeight)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(isSelected ? Palette.selected : hovering ? Palette.hover : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Split button: main action + chevron segment, 2 pt apart.
struct SplitButton: View {
    let title: String
    let menu: OverlayMenu
    let action: () -> Void
    @Environment(AppModel.self) private var model
    @State private var hoverMain = false
    @State private var hoverChevron = false

    var body: some View {
        HStack(spacing: 2) {
            Button(action: action) {
                HStack(spacing: 6) {
                    Image(systemName: "plus").font(.system(size: 13, weight: .bold))
                    Text(title).font(Typo.bodySemibold)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: Metrics.smallButtonHeight)
                .background(UnevenRoundedRectangle(
                    topLeadingRadius: Radius.control, bottomLeadingRadius: Radius.control, style: .continuous
                ).fill(hoverMain ? Palette.selected : Palette.secondaryButton))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoverMain = $0 }
            Button { model.overlay = model.overlay == menu ? nil : menu } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: Metrics.smallButtonHeight)
                    .background(UnevenRoundedRectangle(
                        bottomTrailingRadius: Radius.control, topTrailingRadius: Radius.control, style: .continuous
                    ).fill(hoverChevron || model.overlay == menu ? Palette.selected : Palette.secondaryButton))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoverChevron = $0 }
            .overlayAnchor(menu)
        }
    }
}

/// Toolbar icon buttons at the right of the header strip (view, tags, sort).
struct ToolbarIcon: View {
    let symbol: String
    var isActive = false
    var help: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(isActive ? Palette.accent : .white)
            .frame(width: 30, height: 30)
            .contentShape(Rectangle())
            .help(help)
    }
}

/// Grid / list switch and sort menu shared by the Hosts, Keychain and Known Hosts toolbars.
/// Order matches the reference: view, (tags), sort, 40 pt apart.
struct ViewAndSortControls<Middle: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder var middle: () -> Middle

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 10) {
            Menu {
                Picker("View", selection: $model.gridMode) {
                    Text("Grid").tag(GridMode.grid)
                    Text("List").tag(GridMode.list)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                ToolbarIcon(symbol: model.gridMode == .grid ? "square.grid.2x2.fill" : "list.bullet", help: "View")
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            middle()
            Menu {
                Picker("Sort", selection: $model.sort) {
                    Text(ItemSort.nameAscending.title).tag(ItemSort.nameAscending)
                    Text(ItemSort.nameDescending.title).tag(ItemSort.nameDescending)
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Picker("Date", selection: $model.sort) {
                    Text(ItemSort.newest.title).tag(ItemSort.newest)
                    Text(ItemSort.oldest.title).tag(ItemSort.oldest)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                ToolbarIcon(symbol: "calendar", help: "Sort")
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }
}

extension ViewAndSortControls where Middle == EmptyView {
    init() { self.init { EmptyView() } }
}
