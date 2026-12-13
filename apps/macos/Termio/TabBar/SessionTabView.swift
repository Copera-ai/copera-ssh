import SwiftUI
import TermioCore

/// One session tab. The left slot is the close X while active and the host tile otherwise;
/// connecting tabs are green; a dropped connection shows a reload button (a red dot on the tile
/// when inactive).
struct SessionTabView: View {
    @Environment(AppModel.self) private var model
    let tab: SessionTab
    let isActive: Bool
    let onRename: () -> Void
    @State private var hovering = false
    @State private var closeHovering = false

    private var isConnecting: Bool { tab.state == .connecting && !tab.isNewTabPage }
    private var isBroken: Bool { tab.state == .disconnected || tab.state == .failed }

    var body: some View {
        HStack(spacing: 8) {
            leftSlot.frame(width: 20, height: 20)
            Text(tab.displayTitle)
                .font(Typo.bodyMedium)
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(titleColor)
            Spacer(minLength: 0)
            if isBroken {
                IconButton(symbol: "arrow.clockwise", size: 20, symbolSize: 11, tint: Palette.textSecondary, help: "Reconnect") {
                    reconnect()
                }
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 8)
        .frame(width: isActive ? Metrics.sessionTabActiveWidth : Metrics.sessionTabInactiveWidth, height: Metrics.tabHeight)
        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(fill))
        .contentShape(Rectangle())
        .onTapGesture { model.tabs.selection = .session(tab.id) }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Duplicate") { model.duplicateTab(tab.id) }.disabled(tab.isNewTabPage)
            Button("Rename") { onRename() }.disabled(tab.isNewTabPage)
            Divider()
            Button("Close") { model.closeTab(tab.id) }
        }
        .help(tab.displayTitle)
    }

    @ViewBuilder private var leftSlot: some View {
        if isActive || tab.isNewTabPage {
            Button { model.closeTab(tab.id) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isConnecting ? Palette.success : .white)
                    .frame(width: 20, height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(closeHovering ? Color.white.opacity(0.14) : .clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { closeHovering = $0 }
            .help("Close Tab")
        } else {
            IconTile(symbol: "server.rack", fill: Palette.tileHost, size: 18, symbolSize: 9)
                .overlay(alignment: .topTrailing) {
                    if isBroken {
                        Circle().fill(Palette.danger).frame(width: 7, height: 7).offset(x: 2, y: -2)
                    }
                }
        }
    }

    private var titleColor: Color {
        if isConnecting { return Palette.success }
        return isActive || model.tabs.selection == .vaults || model.tabs.selection == .sftp ? .white : Palette.textSecondary
    }

    private var fill: Color {
        if isConnecting { return isActive ? Palette.successFill : Palette.successFill.opacity(0.7) }
        if isActive { return Palette.selected }
        return hovering ? Palette.hover : Palette.tabInactive
    }

    private func reconnect() {
        model.tabs.setState(.connecting, for: tab.id)
        let context = model.sessionContext(for: tab)
        model.seams.connector.connect(tab: tab.id, target: tab.target, host: context.host, config: context.config, tabs: model.tabs)
    }
}
