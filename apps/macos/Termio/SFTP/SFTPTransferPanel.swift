import SFTPKit
import SwiftUI

/// Bottom panel of the SFTP tab: one row per top-level transfer with direction, progress, rate,
/// ETA and cancel. Collapses to its header.
struct SFTPTransferPanel: View {
    let transfers: SFTPTransferCenter

    var body: some View {
        VStack(spacing: 0) {
            header
            if !transfers.isCollapsed {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(transfers.rows.reversed()) { row in
                            SFTPTransferRowView(row: row) { transfers.cancel(row.id) }
                        }
                    }
                }
                .frame(height: min(CGFloat(transfers.rows.count) * 58, 200))
                .background(Palette.base)
            }
        }
        .overlay(alignment: .top) { Rectangle().fill(Palette.divider).frame(height: 1) }
        .animation(.panelSlide, value: transfers.isCollapsed)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { transfers.isCollapsed.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: transfers.isCollapsed ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.textSecondary)
                    Text("Transfers").font(Typo.bodySemibold).foregroundStyle(.white)
                    Text(summary).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer()
            if transfers.hasFinished {
                Button("Clear finished") { transfers.clearFinished() }
                    .buttonStyle(AppButtonStyle(kind: .ghost, height: 26))
            }
            if transfers.activeCount > 0 {
                Button("Cancel all") { transfers.cancelAll() }
                    .buttonStyle(AppButtonStyle(kind: .ghost, height: 26))
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 38)
        .background(Palette.surface)
    }

    private var summary: String {
        let active = transfers.activeCount
        return active > 0 ? "\(active) in progress" : "All done"
    }
}

private struct SFTPTransferRowView: View {
    let row: SFTPTransferRow
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: Self.symbol(row.direction))
                .font(.system(size: 18))
                .foregroundStyle(tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(row.name).font(Typo.bodyMedium).foregroundStyle(.white).lineLimit(1).truncationMode(.middle)
                    Text(row.direction == .upload ? "to \(row.destinationPath)" : "into \(row.destinationPath)")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.textPlaceholder)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                // A thin bar: the system linear style adds vertical padding that overflows the row.
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.muted.opacity(0.5))
                        Capsule().fill(tint).frame(width: proxy.size.width * min(1, max(0, row.fraction)))
                    }
                }
                .frame(height: 4)
                .opacity(row.state == .queued ? 0.4 : 1)
                Text(SFTPFormat.status(row))
                    .font(Typo.caption)
                    .foregroundStyle(failed ? Palette.dangerText : Palette.textSecondary)
                    .lineLimit(1)
                    .help(row.renamedList)
            }
            if !row.state.isFinished {
                IconButton(symbol: "xmark", size: 26, symbolSize: 11, tint: Palette.textSecondary, help: "Cancel", action: onCancel)
            } else {
                Image(systemName: row.state == .completed ? "checkmark.circle.fill" : "minus.circle")
                    .foregroundStyle(row.state == .completed ? Palette.success : Palette.textSecondary)
                    .frame(width: 26)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 58)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.divider.opacity(0.6)).frame(height: 1) }
    }

    private static func symbol(_ direction: TransferDirection) -> String {
        switch direction {
        case .upload: "arrow.up.circle.fill"
        case .download: "arrow.down.circle.fill"
        case .remoteCopy, .localCopy: "doc.on.doc.fill"
        }
    }

    private var failed: Bool {
        if case .failed = row.state { return true }
        return false
    }

    private var tint: Color {
        if failed { return Palette.danger }
        return row.state == .completed ? Palette.success : Palette.accent
    }
}
