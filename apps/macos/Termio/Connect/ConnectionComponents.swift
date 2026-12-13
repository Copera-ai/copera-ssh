import AppKit
import SSHTransport
import SwiftUI

/// Width of the connecting column (session tab and SFTP pane).
enum ConnectingLayout {
    static let columnWidth: CGFloat = 396
    static let topInset: CGFloat = 93
}

/// Host tile, title, `SSH host:port`, and the Show logs / Copy logs button.
struct ConnectionHeader: View {
    var title: String
    var endpoint: String
    var showsLogs: Bool
    var logLines: [String]
    var onToggleLogs: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            IconTile(symbol: "server.rack", fill: Palette.tileHost)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Typo.bodyMedium).foregroundStyle(.white).lineLimit(1)
                Text(endpoint).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if showsLogs {
                Button("Copy logs") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(logLines.joined(separator: "\n"), forType: .string)
                }
                .buttonStyle(AppButtonStyle(kind: .secondaryOnShell))
            }
            Button(showsLogs ? "Hide logs" : "Show logs", action: onToggleLogs)
                .buttonStyle(AppButtonStyle(kind: .secondaryOnShell))
        }
    }
}

/// The step track: nodes on a 4 pt line; the active node spins; red when failed.
struct ConnectionTrackView: View {
    let track: ConnectionTrack

    var body: some View {
        let tint = track.failed ? Palette.danger : Palette.accent
        ZStack(alignment: .leading) {
            GeometryReader { proxy in
                let width = max(0, proxy.size.width - 24)
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.muted).frame(width: width, height: 4)
                    Capsule().fill(tint).frame(width: width * track.fill, height: 4)
                }
                .offset(x: 12, y: proxy.size.height / 2 - 2)
                .animation(.easeOut(duration: 0.45), value: track.fill)
            }
            HStack(spacing: 0) {
                ForEach(Array(track.nodes.enumerated()), id: \.offset) { index, node in
                    if index > 0 { Spacer(minLength: 0) }
                    TrackNode(node: node, tint: tint)
                }
            }
        }
        .frame(height: 42)
        .animation(.easeOut(duration: 0.25), value: track.nodes.count)
    }
}

private struct TrackNode: View {
    let node: ConnectionTrack.Node
    let tint: Color

    var body: some View {
        Circle()
            .fill(node.state == .pending ? Palette.muted : tint)
            .frame(width: 24, height: 24)
            .overlay {
                Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
            }
            .overlay {
                if node.state == .active, !node.waitsForUser {
                    // Angle from the clock, so only the rotation animates.
                    TimelineView(.animation) { timeline in
                        let turns = timeline.date.timeIntervalSinceReferenceDate / 0.9
                        Circle()
                            .trim(from: 0, to: 0.3)
                            .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(turns.truncatingRemainder(dividingBy: 1) * 360))
                    }
                    .frame(width: 40, height: 40)
                }
            }
            .frame(width: 24, height: 42)
    }

    private var symbol: String {
        if node.waitsForUser, node.step != .hostKey { return "person.fill" }
        switch node.step {
        case .connect: return "powerplug.fill"
        case .hostKey: return "touchid"
        case .shell: return "apple.terminal.fill"
        }
    }
}

/// ssh's `-v` log in a scrolling card (Show logs).
struct ConnectionLogCard: View {
    let lines: [String]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Palette.textSecondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(index)
                    }
                    if lines.isEmpty {
                        Text("No log lines yet.").font(Typo.caption).foregroundStyle(Palette.textPlaceholder)
                    }
                }
                .padding(16)
            }
            .onChange(of: lines.count) { _, count in proxy.scrollTo(count - 1, anchor: .bottom) }
        }
        .frame(maxHeight: 240)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.surface))
    }
}

/// Heading + explanation used by failure and warning states.
struct ConnectionMessage: View {
    var title: String
    var detail: String
    var tint: Color = Palette.dangerText

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(tint)
            Text(detail).font(Typo.body).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A fingerprint in a monospaced, selectable line.
struct FingerprintText: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            Text(value)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(.white)
                .textSelection(.enabled)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
