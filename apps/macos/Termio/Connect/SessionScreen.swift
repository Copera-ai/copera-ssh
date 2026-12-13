import AppKit
import SSHTransport
import SwiftUI
import TerminalKit
import TermioCore

/// A session tab: the connecting column until the first shell, then the terminal (kept across
/// reconnects) with the disconnected toast and, when the reconnect needs an answer, the column
/// over a dimmed terminal.
struct SessionScreen: View {
    let runtime: SessionRuntime
    let context: SessionContext
    let onEditHost: () -> Void

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if runtime.hadShell {
                TerminalArea(runtime: runtime)
                    .transition(.opacity)
            }
            if showsColumn {
                ConnectingScreen(runtime: runtime, context: context, onEditHost: onEditHost)
                    .background(runtime.hadShell ? Palette.sessionShell.opacity(0.94) : Palette.sessionShell)
                    .transition(.opacity)
            }
            if showsToast {
                DisconnectedToast(runtime: runtime, onClose: context.close)
                    .padding(16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.sessionShell)
        .animation(.easeInOut(duration: 0.2), value: runtime.hadShell)
        .animation(.fade, value: showsColumn)
        .animation(.fade, value: showsToast)
    }

    /// The column covers the terminal only when something needs the user.
    private var showsColumn: Bool {
        guard runtime.hadShell else { return true }
        if runtime.broker.pending != nil || runtime.problem != nil { return true }
        if case .failed(.hostKeyChanged) = runtime.stage { return true }
        return false
    }

    private var showsToast: Bool {
        !showsColumn && !runtime.toastDismissed && SessionStateMapping.showsToast(stage: runtime.stage, hadShell: runtime.hadShell)
    }
}

/// The terminal with the reference padding (12 pt left, 8 pt top) on the theme background.
struct TerminalArea: View {
    let runtime: SessionRuntime

    var body: some View {
        TerminalContainer(terminal: runtime.terminal)
            .padding(.leading, 12)
            .padding(.top, 8)
            .background(Color(theme: runtime.terminal.terminalAppearance.theme.background))
    }
}

/// Hosts the runtime's persistent terminal view; re-parents it when the tab is shown again.
struct TerminalContainer: NSViewRepresentable {
    let terminal: TerminalSessionView

    func makeNSView(context _: Context) -> TerminalHostView {
        let view = TerminalHostView()
        view.host(terminal)
        return view
    }

    func updateNSView(_ view: TerminalHostView, context _: Context) {
        if terminal.superview !== view { view.host(terminal) }
    }
}

final class TerminalHostView: NSView {
    private weak var terminal: TerminalSessionView?

    func host(_ terminal: TerminalSessionView) {
        terminal.removeFromSuperview()
        terminal.frame = bounds
        terminal.autoresizingMask = [.width, .height]
        addSubview(terminal)
        self.terminal = terminal
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in self?.terminal?.focus() }
    }
}

extension Color {
    init(theme color: ThemeColor) {
        self.init(red: Double(color.red) / 255, green: Double(color.green) / 255, blue: Double(color.blue) / 255)
    }
}
