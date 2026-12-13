import SFTPKit
import SwiftUI
import TermioCore

/// Phase 8: the SFTP home tab. `RootView` rebuilds the view on every tab switch, so all state
/// lives in one `SFTPWorkspace` created here, once.
@MainActor
struct SFTPContent: SFTPContentProviding {
    let services: AppServices
    let workspace: SFTPWorkspace

    init(services: AppServices) {
        self.services = services
        workspace = SFTPWorkspace(services: services)
    }

    func content(hosts _: [Host]) -> AnyView {
        AnyView(SFTPView(workspace: workspace))
    }

    func open(host: Host) {
        workspace.open(host: host)
    }
}

/// Named coordinate space of the SFTP tab (menus are positioned in it).
enum SFTPSpace {
    static let name = "sftp-tab"
}

/// Two equal panes, the transfer panel below, then in-window menus and dialogs on top.
struct SFTPView: View {
    let workspace: SFTPWorkspace

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                SFTPPaneView(workspace: workspace, pane: workspace.left)
                Rectangle().fill(Palette.divider).frame(width: 1)
                SFTPPaneView(workspace: workspace, pane: workspace.right)
            }
            if !workspace.transfers.rows.isEmpty {
                SFTPTransferPanel(transfers: workspace.transfers)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.panelSlide, value: workspace.transfers.rows.isEmpty)
        .background(Palette.base)
        .coordinateSpace(name: SFTPSpace.name)
        .overlay { SFTPMenuLayer(workspace: workspace) }
        .overlay { SFTPModalLayer(workspace: workspace) }
        .onAppear { workspace.startIfNeeded() }
    }
}

/// The open Actions or context menu, over a click-catcher that closes it.
private struct SFTPMenuLayer: View {
    let workspace: SFTPWorkspace

    var body: some View {
        GeometryReader { proxy in
            if let request = workspace.menu {
                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { close() }
                    SFTPMenuView(workspace: workspace, request: request)
                        .fixedSize()
                        .offset(x: clampedX(request.origin.x, in: proxy.size.width), y: request.origin.y)
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                .transition(.opacity)
                .onExitCommand { close() }
            }
        }
        .animation(.fade, value: workspace.menu)
    }

    private func close() {
        workspace.menu = nil
        for side in SFTPSide.allCases { workspace.pane(side).contextRowID = nil }
    }

    private func clampedX(_ x: CGFloat, in width: CGFloat) -> CGFloat {
        min(max(8, x), max(8, width - SFTPMenuView.width - 8))
    }
}

/// Menu rows for one request (Actions: every item; row / empty area: the §8 subsets).
struct SFTPMenuView: View {
    static let width: CGFloat = 236
    let workspace: SFTPWorkspace
    let request: SFTPMenuRequest

    var body: some View {
        let pane = workspace.pane(request.side)
        let state = menuState(pane)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(SFTPMenus.items(request.context), id: \.self) { action in
                if action == .close || action == .refresh {
                    Rectangle().fill(Palette.divider).frame(height: 1).padding(.vertical, 4)
                }
                MenuRow(
                    symbol: Self.symbol(action), title: SFTPMenus.title(action, showHidden: state.showHidden),
                    isDisabled: !SFTPMenus.isEnabled(action, state),
                    tint: SFTPMenus.isDestructive(action) ? Palette.dangerText : .white
                ) {
                    pane.contextRowID = nil
                    workspace.perform(action, on: request.side, rowID: request.rowID)
                }
            }
        }
        .popoverSurface(width: Self.width)
    }

    /// For a row menu the right-clicked row counts as selected.
    private func menuState(_ pane: SFTPPane) -> SFTPMenus.State {
        var state = workspace.menuState(request.side)
        if let row = request.rowID, let browser = pane.browser {
            state.selectionCount = SFTPSelection.contextClick(row, current: browser.selection).count
        }
        return state
    }

    static func symbol(_ action: BrowserAction) -> String {
        switch action {
        case .open: "arrow.up.forward.square"
        case .copyToTarget: "arrow.left.arrow.right"
        case .rename: "pencil"
        case .delete: "trash"
        case .refresh: "arrow.clockwise"
        case .newFolder: "folder.badge.plus"
        case .toggleHiddenFiles: "eye"
        case .editPermissions: "lock.shield"
        case .selectAll: "checklist"
        case .close: "xmark.circle"
        }
    }
}
