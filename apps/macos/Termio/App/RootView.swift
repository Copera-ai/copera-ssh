import SwiftUI
import TermioCore

/// Window content: tab bar on top, the selected tab below, then in-window menus and modals.
struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let account = model.account, let gate = account.gate {
            AccountGateView(account: account, gate: gate)
                .ignoresSafeArea()
                .frame(minWidth: Metrics.minWindowWidth, minHeight: Metrics.minWindowHeight)
                .preferredColorScheme(.dark)
                .background(WindowChrome(model: model))
            #if DEBUG
                .background(DebugChannelView(model: model))
            #endif
        } else {
            app
        }
    }

    private var app: some View {
        VStack(spacing: 0) {
            TabBarView()
            ZStack {
                switch model.tabs.selection {
                case .vaults:
                    VaultsView()
                case .sftp:
                    model.seams.sftpContent.content(hosts: Array(model.snapshot.hosts.values))
                case let .session(id):
                    if let tab = model.tabs.tab(id) {
                        if tab.isNewTabPage {
                            NewTabPage(tabID: id)
                        } else {
                            model.seams.sessionContent.content(for: model.sessionContext(for: tab))
                                .id(tab.id)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
            .animation(.fade, value: model.tabs.selection)
        }
        .background(Palette.base)
        .ignoresSafeArea()
        .frame(minWidth: Metrics.minWindowWidth, minHeight: Metrics.minWindowHeight)
        .preferredColorScheme(.dark)
        .overlayPreferenceValue(OverlayAnchorKey.self) { anchors in
            OverlayMenuLayer(anchors: anchors)
        }
        .overlay {
            if let request = model.confirm {
                ConfirmModal(request: request).transition(.opacity)
            }
        }
        .animation(.fade, value: model.confirm?.id)
        .modifier(AccountSheets(account: model.account))
        .modifier(SharingSheets(account: model.account))
        .background(WindowChrome(model: model))
        #if DEBUG
            .background(DebugChannelView(model: model))
        #endif
    }
}

// MARK: In-window menus

struct OverlayAnchorKey: PreferenceKey {
    static let defaultValue: [OverlayMenu: Anchor<CGRect>] = [:]

    static func reduce(value: inout [OverlayMenu: Anchor<CGRect>], nextValue: () -> [OverlayMenu: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// Marks the control an in-window menu hangs from.
    func overlayAnchor(_ menu: OverlayMenu) -> some View {
        anchorPreference(key: OverlayAnchorKey.self, value: .bounds) { [menu: $0] }
    }
}

private struct OverlayMenuLayer: View {
    @Environment(AppModel.self) private var model
    let anchors: [OverlayMenu: Anchor<CGRect>]

    var body: some View {
        GeometryReader { proxy in
            if let menu = model.overlay, let anchor = anchors[menu] {
                let rect = proxy[anchor]
                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { model.overlay = nil }
                    content(for: menu)
                        .fixedSize()
                        .alignmentGuide(.leading) { dimensions in
                            alignsRight(menu) ? -(rect.maxX - dimensions.width) : -menuX(menu, rect)
                        }
                        .alignmentGuide(.top) { _ in -(rect.maxY + 6) }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                .transition(.opacity)
            }
        }
        .animation(.fade, value: model.overlay)
    }

    private nonisolated func alignsRight(_ menu: OverlayMenu) -> Bool { menu == .tagFilter }

    private nonisolated func menuX(_ menu: OverlayMenu, _ rect: CGRect) -> CGFloat {
        switch menu {
        case .vaultSwitcher: rect.minX - (Metrics.homeTabActiveWidth - 30)
        case .newHostMenu, .newKeyMenu: rect.minX - 102
        case .tagFilter: rect.minX
        }
    }

    @ViewBuilder
    private func content(for menu: OverlayMenu) -> some View {
        switch menu {
        case .vaultSwitcher: VaultSwitcherMenu()
        case .tagFilter: TagFilterPopover()
        case .newHostMenu:
            VStack(spacing: 0) {
                MenuRow(symbol: "square.grid.2x2.fill", title: "New Group") { model.startNewGroup() }
            }
            .popoverSurface(width: 210)
        case .newKeyMenu:
            VStack(spacing: 0) {
                MenuRow(symbol: "wand.and.stars", title: "Generate key") {
                    model.overlay = nil
                    model.openNewKey()
                }
            }
            .popoverSurface(width: 210)
        }
    }
}
