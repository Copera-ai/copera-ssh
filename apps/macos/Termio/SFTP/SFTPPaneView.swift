import SFTPKit
import SwiftUI
import TermioCore

/// One pane: host picker, empty state, connecting column, or the file browser.
struct SFTPPaneView: View {
    let workspace: SFTPWorkspace
    let pane: SFTPPane

    var body: some View {
        Group {
            if pane.isPicking {
                SFTPHostPicker(workspace: workspace, pane: pane)
            } else {
                switch pane.phase {
                case .empty:
                    EmptyStateView(
                        symbol: "folder.fill", title: "Browse a host",
                        message: "Pick a saved host to browse its files over SFTP,\nor open this Mac's files."
                    ) {
                        HStack(spacing: 10) {
                            Button("Choose host") { pane.isPicking = true }
                                .buttonStyle(AppButtonStyle(kind: .secondary))
                            Button("Local") { workspace.openLocal(pane.side) }
                                .buttonStyle(AppButtonStyle(kind: .ghost))
                        }
                        .padding(.top, 22)
                    }
                    .background(Palette.base)
                case let .connecting(connector):
                    SFTPConnectingView(workspace: workspace, pane: pane, connector: connector)
                case let .browsing(browser):
                    SFTPBrowserView(workspace: workspace, pane: pane, browser: browser)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .transition(.opacity)
        .animation(.fade, value: pane.isPicking)
    }
}

/// Header, path bar, columns and rows of a browsing pane.
struct SFTPBrowserView: View {
    let workspace: SFTPWorkspace
    let pane: SFTPPane
    let browser: BrowserModel

    var body: some View {
        VStack(spacing: 0) {
            SFTPPaneHeader(workspace: workspace, pane: pane, browser: browser)
            SFTPPathBarView(pane: pane, browser: browser)
            SFTPFileList(workspace: workspace, pane: pane, browser: browser)
            SFTPNoticeBar(workspace: workspace, pane: pane, browser: browser)
        }
    }
}

/// Source tile + name (click: host picker), Filter, Actions ▾.
struct SFTPPaneHeader: View {
    let workspace: SFTPWorkspace
    let pane: SFTPPane
    @Bindable var browser: BrowserModel
    @FocusState private var filterFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Button { pane.isPicking = true } label: {
                HStack(spacing: 10) {
                    IconTile(symbol: pane.symbol, fill: pane.isRemote ? Palette.tileHost : Palette.tileKey, size: 26, symbolSize: 12)
                    Text(pane.title).font(Typo.bodyMedium).foregroundStyle(.white).lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Choose another host")
            Spacer(minLength: 8)
            filter
            actionsButton
        }
        .padding(.horizontal, 16)
        .frame(height: 58)
        .background(Palette.surface)
    }

    private var filter: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .semibold))
            if pane.isFilterActive || !browser.filterText.isEmpty {
                TextField("", text: $browser.filterText, prompt: Text("Filter").foregroundStyle(Palette.textPlaceholder))
                    .textFieldStyle(.plain)
                    .font(Typo.body)
                    .frame(width: 120)
                    .focused($filterFocused)
                    .onAppear { filterFocused = pane.isFilterActive }
                    .onChange(of: filterFocused) { _, focused in if !focused { pane.isFilterActive = false } }
                    .onExitCommand {
                        browser.filterText = ""
                        pane.isFilterActive = false
                    }
                if !browser.filterText.isEmpty {
                    Button { browser.filterText = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Text("Filter").font(Typo.body)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .frame(height: 30)
        .contentShape(Rectangle())
        .onTapGesture { pane.isFilterActive = true }
    }

    private var actionsButton: some View {
        let isOpen = workspace.menu?.side == pane.side && workspace.menu?.context == .actions
        return GeometryReader { proxy in
            let frame = proxy.frame(in: .named(SFTPSpace.name))
            Button {
                workspace.menu = isOpen ? nil : SFTPMenuRequest(
                    side: pane.side, context: .actions, rowID: nil,
                    origin: CGPoint(x: frame.maxX - SFTPMenuView.width, y: frame.maxY + 6)
                )
            } label: {
                HStack(spacing: 5) {
                    Text("Actions").font(Typo.body)
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(.white)
                .frame(width: proxy.size.width, height: proxy.size.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(width: 86, height: 30)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SFTPSpace.name)) } action: { pane.actionsFrame = $0 }
    }
}

/// Back / forward, then the folder segments; a click on the empty part edits the path as text.
struct SFTPPathBarView: View {
    let pane: SFTPPane
    @Bindable var browser: BrowserModel
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            IconButton(symbol: "chevron.left", symbolSize: 13, tint: browser.canGoBack ? .white : Palette.textDisabled, help: "Back") {
                Task { await browser.goBack() }
            }
            .disabled(!browser.canGoBack)
            IconButton(
                symbol: "chevron.right", symbolSize: 13, tint: browser.canGoForward ? .white : Palette.textDisabled, help: "Forward"
            ) {
                Task { await browser.goForward() }
            }
            .disabled(!browser.canGoForward)
            .padding(.trailing, 6)
            if browser.isEditingPath {
                TextField("", text: $browser.editablePath)
                    .textFieldStyle(.plain)
                    .font(Typo.body)
                    .foregroundStyle(.white)
                    .focused($focused)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: Radius.small, style: .continuous).fill(Palette.searchFill))
                    .onAppear { focused = true }
                    .onSubmit { Task { await pane.commitTypedPath() } }
                    .onExitCommand { browser.cancelEditingPath() }
                    .onChange(of: focused) { _, isFocused in if !isFocused { browser.cancelEditingPath() } }
            } else {
                segments
            }
            if browser.isLoading {
                ProgressView().controlSize(.small).padding(.leading, 6)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 43)
        .background(Palette.surface)
    }

    private var segments: some View {
        HStack(spacing: 4) {
            let items = SFTPPathBar.segments(browser.path)
            ForEach(Array(items.enumerated()), id: \.element.id) { index, segment in
                if index > 0 {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.textSecondary)
                }
                SFTPPathSegmentButton(segment: segment, isLast: index == items.count - 1) {
                    Task { await browser.navigate(to: segment.path) }
                }
            }
            Color.clear
                .frame(maxWidth: .infinity, minHeight: 30)
                .contentShape(Rectangle())
                .onTapGesture { browser.beginEditingPath() }
                .help("Click to type a path")
        }
    }
}

private struct SFTPPathSegmentButton: View {
    let segment: SFTPPathSegment
    let isLast: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if !segment.isEllipsis {
                    Image(systemName: "folder.fill").font(.system(size: 13)).foregroundStyle(SFTPColors.folder)
                }
                Text(segment.name).font(Typo.body).foregroundStyle(isLast ? .white : Color(hex: 0xC9CCD6)).lineLimit(1)
            }
            .padding(.horizontal, 6)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: Radius.small, style: .continuous).fill(hovering ? Palette.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(segment.path)
    }
}

/// Errors and notices at the bottom of a pane; a lost connection offers Reconnect.
struct SFTPNoticeBar: View {
    let workspace: SFTPWorkspace
    let pane: SFTPPane
    let browser: BrowserModel

    var body: some View {
        if let text = pane.notice ?? browser.lastError?.description {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                Text(text).font(Typo.caption).foregroundStyle(.white).lineLimit(2)
                Spacer(minLength: 8)
                if pane.isConnectionLost, let host = pane.host {
                    Button("Reconnect") { workspace.connect(pane.side, to: host) }
                        .buttonStyle(AppButtonStyle(kind: .primary, height: Metrics.smallButtonHeight))
                }
                IconButton(symbol: "xmark", size: 24, symbolSize: 11, tint: Palette.textSecondary, help: "Dismiss") {
                    pane.notice = nil
                    browser.lastError = nil
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Palette.surface)
            .overlay(alignment: .top) { Rectangle().fill(Palette.divider).frame(height: 1) }
        }
    }
}

enum SFTPColors {
    static let folder = Color(hex: 0x5EB6F2)
    static let selection = Color(hex: 0x1C86F6).opacity(0.32)
    static let rowHover = Color(hex: 0x2C2F40)
    static let match = Color(hex: 0xF7A23B)
}
