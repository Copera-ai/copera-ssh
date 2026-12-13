import SwiftUI
import TermioCore

/// Fallback for a session tab with no live runtime (previews, placeholder seams): host row, step
/// track, Close.
struct ConnectingPlaceholder: View {
    let context: SessionContext

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                IconTile(symbol: "server.rack", fill: Palette.tileHost)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.tab.displayTitle).font(Typo.bodyMedium).foregroundStyle(.white).lineLimit(1)
                    Text(endpoint).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
                Spacer()
                Button("Show logs") {}
                    .buttonStyle(AppButtonStyle(kind: .secondaryOnShell))
                    .disabled(true)
            }
            StepTrack(state: context.tab.state)
                .padding(.top, 26)
            Text(statusText)
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
                .padding(.top, 22)
            Button("Close") { context.close() }
                .buttonStyle(AppButtonStyle(kind: .secondaryOnShell))
                .padding(.top, 20)
        }
        .frame(width: 396)
        .padding(.top, 93)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.sessionShell)
    }

    private var endpoint: String {
        if let host = context.host {
            let port = context.config?.port ?? EffectiveConfig.defaultPort
            return "SSH \(host.address):\(port)"
        }
        if case let .quickConnect(target) = context.tab.target {
            return "SSH \(target.address):\(target.port ?? EffectiveConfig.defaultPort)"
        }
        return "SSH"
    }

    private var statusText: String {
        context.host == nil && context.tab.target != .newTab && !isQuickConnect
            ? "This host is no longer in the vault."
            : "This session is not running. Close the tab and connect again."
    }

    private var isQuickConnect: Bool {
        if case .quickConnect = context.tab.target { return true }
        return false
    }
}

/// Plug → shell track. The active node spins while connecting.
struct StepTrack: View {
    let state: SessionState

    var body: some View {
        let failed = state == .failed || state == .disconnected
        let tint = failed ? Palette.danger : Palette.accent
        ZStack {
            HStack(spacing: 0) {
                Rectangle().fill(state == .connected ? tint : Palette.muted).frame(height: 4)
            }
            .padding(.horizontal, 20)
            HStack {
                node(symbol: "powerplug.fill", fill: tint)
                    .overlay {
                        if state == .connecting {
                            // Angle from the clock, so only the rotation animates (an implicit
                            // repeatForever animation would also animate the layout position).
                            TimelineView(.animation) { timeline in
                                let turns = timeline.date.timeIntervalSinceReferenceDate / 0.9
                                Circle()
                                    .trim(from: 0, to: 0.3)
                                    .stroke(Palette.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                    .rotationEffect(.degrees(turns.truncatingRemainder(dividingBy: 1) * 360))
                            }
                            .frame(width: 40, height: 40)
                        }
                    }
                Spacer()
                node(symbol: "apple.terminal.fill", fill: state == .connected ? tint : Palette.muted)
            }
        }
        .frame(height: 42)
    }

    private func node(symbol: String, fill: Color) -> some View {
        Circle()
            .fill(fill)
            .frame(width: 24, height: 24)
            .overlay { Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(.white) }
    }
}
