import SSHTransport
import SwiftUI

/// Bottom-left toast over a terminal whose connection dropped: countdown ring while an automatic
/// reconnect is scheduled, Reconnect (↵), Close terminal, and an X that hides it.
struct DisconnectedToast: View {
    let runtime: SessionRuntime
    let onClose: () -> Void
    @State private var longestCountdown = 1

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            indicator.frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Typo.bodySemibold).foregroundStyle(.white)
                Text(detail).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(2)
            }
            .frame(width: 230, alignment: .leading)
            Button {
                runtime.reconnect()
            } label: {
                HStack(spacing: 6) {
                    Text("Reconnect")
                    Image(systemName: "return").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                }
            }
            .buttonStyle(AppButtonStyle(kind: .primary, height: Metrics.smallButtonHeight))
            .keyboardShortcut(.defaultAction)
            .disabled(isReconnecting)
            Button("Close terminal", action: onClose)
                .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight))
            IconButton(symbol: "xmark", size: 24, symbolSize: 11, tint: Palette.textSecondary, help: "Hide") {
                runtime.cancelReconnect()
                runtime.toastDismissed = true
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.popoverBorder))
        .shadow(color: .black.opacity(0.35), radius: 16, y: 6)
        .onChange(of: runtime.reconnectCountdown) { _, value in
            if let value, value > longestCountdown || value == 0 { longestCountdown = max(value, 1) }
        }
    }

    private var isReconnecting: Bool {
        guard runtime.reconnectCountdown == nil, let stage = runtime.stage else { return false }
        return !stage.isFinal
    }

    private var title: String {
        isReconnecting ? "Reconnecting\u{2026}" : "Connection lost"
    }

    private var detail: String {
        if let seconds = runtime.reconnectCountdown { return "Trying again in \(seconds) s. Scrollback is kept." }
        if isReconnecting { return "Opening a new session in this tab." }
        if let failure = runtime.stage?.failure { return ConnectionCopy.failure(failure).detail }
        return "The session ended."
    }

    @ViewBuilder private var indicator: some View {
        if let seconds = runtime.reconnectCountdown {
            ZStack {
                Circle().stroke(Palette.muted, lineWidth: 3)
                Circle()
                    .trim(from: 0, to: Double(seconds) / Double(max(longestCountdown, seconds, 1)))
                    .stroke(Palette.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 1), value: seconds)
                Text("\(seconds)").font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
            }
        } else if isReconnecting {
            ProgressView().controlSize(.small)
        } else {
            Image(systemName: "bolt.horizontal.circle.fill").font(.system(size: 26)).foregroundStyle(Palette.danger)
        }
    }
}
