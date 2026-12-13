import SwiftUI
import TermioCore

/// The 50 pt strip that is both title bar and tab bar: Vaults (with the vault switcher
/// chevron), SFTP, session tabs, `+`.
struct TabBarView: View {
    @Environment(AppModel.self) private var model
    @State private var renaming: UUID?
    @State private var renameText = ""

    /// On a connected terminal the bar takes the terminal's background, so the window reads as one surface.
    private var barColor: Color {
        guard case let .session(id) = model.tabs.selection, model.tabs.tab(id)?.state == .connected,
              let manager = model.seams.sessionContent as? SessionManager, let runtime = manager.runtimes[id]
        else { return Palette.chrome }
        return Color(theme: runtime.terminal.terminalAppearance.theme.background)
    }

    var body: some View {
        let selection = model.tabs.selection
        let onSession = if case .session = selection { true } else { false }
        HStack(spacing: Metrics.tabGap) {
            VaultsHomeTab(isActive: selection == .vaults, dimmed: onSession)
            HomeTab(
                title: "SFTP", symbol: "folder.fill", isActive: selection == .sftp, dimmed: onSession
            ) { model.tabs.selection = .sftp }
            if !model.tabs.tabs.isEmpty {
                Rectangle().fill(Palette.divider).frame(width: 1, height: 18).padding(.horizontal, 2)
            }
            ForEach(model.tabs.tabs) { tab in
                SessionTabView(tab: tab, isActive: selection == .session(tab.id)) {
                    renameText = tab.displayTitle
                    renaming = tab.id
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .leading)))
            }
            IconButton(symbol: "plus", size: 28, symbolSize: 15, tint: Palette.textSecondary, help: "New Tab") {
                model.tabs.openNewTabPage()
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, Metrics.tabsLeading)
        .padding(.trailing, 12)
        .frame(height: Metrics.tabBarHeight)
        .frame(maxWidth: .infinity)
        .background {
            barColor
                .gesture(WindowDragGesture())
                .allowsWindowActivationEvents(true)
        }
        .overlay(alignment: .bottom) {
            if !onSession { Rectangle().fill(Color(hex: 0x262936)).frame(height: 1) }
        }
        .animation(.tabResize, value: model.tabs.tabs)
        .animation(.tabResize, value: selection)
        .alert("Rename Tab", isPresented: renameBinding) {
            TextField("Title", text: $renameText)
            Button("Rename") {
                if let renaming { model.tabs.rename(renaming, to: renameText) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var renameBinding: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }
}

/// Fixed `Vaults` tab. Active: main segment + chevron segment (vault switcher).
private struct VaultsHomeTab: View {
    @Environment(AppModel.self) private var model
    let isActive: Bool
    let dimmed: Bool
    @State private var hovering = false
    @State private var chevronHovering = false

    var body: some View {
        HStack(spacing: 1) {
            Button { model.tabs.selection = .vaults } label: {
                HomeTabLabel(title: "Vaults", symbol: "shield.lefthalf.filled", dimmed: dimmed)
                    .frame(width: isActive ? Metrics.homeTabActiveWidth - 31 : Metrics.homeTabInactiveWidth)
                    .frame(height: Metrics.tabHeight)
                    .background(segment(fill: isActive ? Palette.tabActive : Palette.tabInactive, hovering: hovering))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            if isActive {
                Button { model.overlay = model.overlay == .vaultSwitcher ? nil : .vaultSwitcher } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: Metrics.tabHeight)
                        .background(segment(fill: Palette.tabActive, hovering: chevronHovering || model.overlay == .vaultSwitcher))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { chevronHovering = $0 }
                .overlayAnchor(.vaultSwitcher)
                .transition(.opacity)
            }
        }
    }

    private func segment(fill: Color, hovering: Bool) -> some View {
        RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
            .fill(hovering ? Palette.hover : fill)
    }
}

private struct HomeTab: View {
    let title: String
    let symbol: String
    let isActive: Bool
    let dimmed: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HomeTabLabel(title: title, symbol: symbol, dimmed: dimmed)
                .frame(width: isActive ? Metrics.homeTabActiveWidth : Metrics.homeTabInactiveWidth, height: Metrics.tabHeight)
                .background(
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .fill(hovering ? Palette.hover : isActive ? Palette.tabActive : Palette.tabInactive)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct HomeTabLabel: View {
    let title: String
    let symbol: String
    let dimmed: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
            Text(title).font(Typo.bodyMedium).lineLimit(1)
        }
        .foregroundStyle(dimmed ? Palette.textSecondary : .white)
    }
}
