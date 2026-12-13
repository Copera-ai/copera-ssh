// Two ways to bind a SwiftTerm view to /usr/bin/ssh in a PTY, behind one protocol so the
// self-tests can run against both (S4_PTY=own|local).
import AppKit
import SwiftTerm

@MainActor
protocol TerminalSession: AnyObject {
    var view: TerminalView { get }
    var label: String { get }
    /// Called on the main actor once the child has exited and its output was delivered.
    var onExit: ((_ exitCode: Int32?) -> Void)? { get set }
    var onSizeChanged: ((_ cols: Int, _ rows: Int) -> Void)? { get set }
    /// Bytes read from the PTY so far, when the session can count them.
    var bytesRead: Int? { get }
    func start(executable: String, arguments: [String], environment: [String: String]) throws
    func terminate()
}

// MARK: - A: plain TerminalView + our PTYProcess (recommended)

/// The view's delegate is @MainActor (TerminalViewDelegate is a @MainActor protocol), the
/// PTY lives on its own queue, and the only bridges are Sendable: `view.feedSender` for
/// output (any thread) and `PTYProcess.write` for input.
@MainActor
final class OwnPTYSession: NSObject, TerminalSession, TerminalViewDelegate {
    let view: TerminalView
    let label = "own"
    var onExit: ((Int32?) -> Void)?
    var onSizeChanged: ((Int, Int) -> Void)?
    private var process: PTYProcess?
    var bytesRead: Int? { process?.bytesRead }

    init(frame: NSRect, options: TerminalOptions) {
        view = TerminalView(frame: frame, font: nil, options: options)
        super.init()
        view.terminalDelegate = self
    }

    func start(executable: String, arguments: [String], environment: [String: String]) throws {
        let dims = view.terminalStateSnapshot().dimensions
        let feeder = view.feedSender          // Sendable, thread-safe
        process = try PTYProcess(
            .init(executable: executable, arguments: arguments, environment: environment,
                  size: winsize(ws_row: UInt16(dims.rows), ws_col: UInt16(dims.cols), ws_xpixel: 0, ws_ypixel: 0),
                  cttyTrampoline: Self.trampoline),
            onOutput: { chunk in
                // Off the main actor: parse happens on SwiftTerm's side, the view coalesces frames.
                feeder.feed(byteArray: Array(chunk)[...])
            },
            onExit: { [weak self] code, _ in
                Task { @MainActor in self?.onExit?(code) }
            })
    }

    func terminate() { process?.terminate() }

    /// S4_CTTY=0 spawns ssh directly (demonstrates the missing-SIGWINCH pitfall).
    static var trampoline: String? {
        guard ProcessInfo.processInfo.environment["S4_CTTY"] != "0" else { return nil }
        return Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("S4PtyExec").path
    }

    // MARK: TerminalViewDelegate (all @MainActor)
    func send(source: TerminalView, data: ArraySlice<UInt8>) { process?.write(Array(data)) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        process?.resize(cols: newCols, rows: newRows)
        onSizeChanged?(newCols, newRows)
    }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func clipboardCopy(source: TerminalView, content: Data) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(content, forType: .string)
    }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

// MARK: - B: SwiftTerm's LocalProcessTerminalView (forkpty inside SwiftTerm)

@MainActor
final class LocalProcessSession: NSObject, TerminalSession, LocalProcessTerminalViewDelegate {
    private let local: LocalProcessTerminalView
    var view: TerminalView { local }
    let label = "local"
    var onExit: ((Int32?) -> Void)?
    var onSizeChanged: ((Int, Int) -> Void)?
    var bytesRead: Int? { nil }   // output is parsed on SwiftTerm's IO thread, bytes not exposed

    init(frame: NSRect, options: TerminalOptions) {
        local = LocalProcessTerminalView(frame: frame, font: nil, options: options)
        super.init()
        local.processDelegate = self
    }

    func start(executable: String, arguments: [String], environment: [String: String]) throws {
        // `environment: nil` would inject Terminal.getEnvironmentVariables (inherits LANG, etc.).
        local.startProcess(executable: executable, args: arguments,
                           environment: environment.map { "\($0.key)=\($0.value)" })
    }

    func terminate() { local.terminate() }

    // MARK: LocalProcessTerminalViewDelegate (@MainActor protocol)
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
        onSizeChanged?(newCols, newRows)
    }
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func processTerminated(source: TerminalView, exitCode: Int32?) { onExit?(exitCode) }
}

// MARK: - Look: Dracula + font

enum Dracula {
    static func c(_ hex: UInt32) -> SwiftTerm.Color {
        .init(red8: UInt16(hex >> 16 & 0xff), green8: UInt16(hex >> 8 & 0xff), blue8: UInt16(hex & 0xff))
    }
    static func ns(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }
    static let ansi: [UInt32] = [
        0x21222C, 0xFF5555, 0x50FA7B, 0xF1FA8C, 0xBD93F9, 0xFF79C6, 0x8BE9FD, 0xF8F8F2,
        0x6272A4, 0xFF6E6E, 0x69FF94, 0xFFFFA5, 0xD6ACFF, 0xFF92DF, 0xA4FFFF, 0xFFFFFF,
    ]

    @MainActor static func apply(to view: TerminalView) {
        view.installColors(ansi.map(c))
        view.nativeForegroundColor = ns(0xF8F8F2)
        view.nativeBackgroundColor = ns(0x282A36)
        view.caretColor = ns(0xF8F8F2)
        view.selectedTextBackgroundColor = ns(0x44475A)
        view.font = NSFont(name: "SF Mono", size: 13) ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
    }
}
