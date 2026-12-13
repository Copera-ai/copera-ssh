import AppKit
import SwiftTerm

/// A terminal pane: hosts SwiftTerm's `TerminalView`, acts as its delegate and bridges it to a
/// `TerminalIO`. Output is fed through the view's Sendable `feedSender` off the main actor;
/// input and size changes come back through the delegate on the main actor.
@MainActor
public final class TerminalSessionView: NSView {
    /// OSC 0/2 title changes.
    public var onTitleChange: ((String) -> Void)?
    /// The bell rang (bell mode `.sound` or `.visual`).
    public var onBell: (() -> Void)?
    /// The attached output stream ended (the process exited or the connection closed).
    public var onOutputFinished: (() -> Void)?

    public private(set) var terminalAppearance: TerminalAppearance
    /// Where copy, paste and OSC 52 go. Defaults to the general pasteboard; tests inject a private one.
    public var pasteboard: NSPasteboard

    let terminalView: HostedTerminalView
    private(set) var io: (any TerminalIO)?
    private var outputTask: Task<Void, Never>?
    private var attachmentID = 0

    public init(appearance: TerminalAppearance = .init(), pasteboard: NSPasteboard = .general) {
        terminalAppearance = appearance
        self.pasteboard = pasteboard
        let frame = NSRect(x: 0, y: 0, width: 640, height: 400)
        var options = TerminalOptions.default
        options.scrollback = appearance.scrollbackLines
        options.cursorStyle = appearance.cursorStyle.swiftTerm
        terminalView = HostedTerminalView(frame: frame, font: appearance.resolvedFont, options: options)
        super.init(frame: frame)
        terminalView.autoresizingMask = [.width, .height]
        terminalView.frame = bounds
        addSubview(terminalView)
        terminalView.owner = self
        terminalView.terminalDelegate = self
        apply(appearance)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Current grid size in cells.
    public var terminalSize: (cols: Int, rows: Int) {
        let dims = terminalView.terminalStateSnapshot().dimensions
        return (dims.cols, dims.rows)
    }

    // MARK: Appearance

    public func apply(_ appearance: TerminalAppearance) {
        terminalAppearance = appearance
        let theme = appearance.theme
        terminalView.installColors(theme.ansi.map(\.swiftTerm))
        terminalView.nativeForegroundColor = theme.foreground.nsColor
        terminalView.nativeBackgroundColor = theme.background.nsColor
        terminalView.caretColor = theme.cursor.nsColor
        terminalView.selectedTextBackgroundColor = theme.selection.nsColor
        let font = appearance.resolvedFont
        if terminalView.font != font {
            terminalView.font = font
        }
        terminalView.changeScrollback(max(appearance.scrollbackLines, 0))
        terminalView.setCursorStyle(appearance.cursorStyle.swiftTerm)
        terminalView.optionAsMetaKey = appearance.optionAsMeta
        terminalView.bellStyle = appearance.swiftTermBellStyle
    }

    // MARK: IO

    /// Binds the view to `io`, replacing any previous attachment. Output is consumed until the
    /// stream finishes, then `onOutputFinished` runs (unless detached first).
    public func attach(_ io: any TerminalIO) {
        detach()
        attachmentID &+= 1
        let id = attachmentID
        self.io = io
        let size = terminalSize
        io.resize(cols: size.cols, rows: size.rows)

        let feeder = terminalView.feedSender   // Sendable; the loop never captures the view
        let stream = io.output
        outputTask = Task.detached { [weak self] in
            for await chunk in stream {
                if Task.isCancelled { break }
                feeder.feed(byteArray: chunk[...])
            }
            guard !Task.isCancelled else { return }
            await self?.outputFinished(attachmentID: id)
        }
    }

    /// Stops consuming output and drops the IO. Does not call `onOutputFinished`.
    public func detach() {
        outputTask?.cancel()
        outputTask = nil
        io = nil
        attachmentID &+= 1
    }

    private func outputFinished(attachmentID id: Int) {
        guard id == attachmentID else { return }
        outputTask = nil
        onOutputFinished?()
    }

    /// Sends text as if typed (snippets, startup commands).
    public func send(text: String) {
        terminalView.send(txt: text)
    }

    /// Makes the terminal the window's first responder.
    public func focus() {
        window?.makeFirstResponder(terminalView)
    }

    // MARK: Clipboard and editing

    public var hasSelection: Bool { terminalView.selectionActive }

    /// Copies the selection to `pasteboard`. Returns false when nothing is selected.
    @discardableResult
    public func copySelection() -> Bool {
        guard let text = terminalView.getSelection(), !text.isEmpty else { return false }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        return true
    }

    /// Pastes `pasteboard` text; bracketed when the remote program enabled bracketed paste.
    public func paste() {
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return }
        terminalView.pasteText(text)
    }

    public func selectAll() {
        terminalView.selectAll()
    }

    /// Clears the screen and the scrollback locally; the remote program is not told.
    public func clear() {
        terminalView.selectNone()
        terminalView.feedSender.feed(text: "\u{1b}[H\u{1b}[2J")
        terminalView.clearScrollback()
    }

    func makeContextMenu() -> NSMenu {
        let menu = NSMenu(title: "Terminal")
        menu.autoenablesItems = false
        let copy = menu.addItem(withTitle: "Copy", action: #selector(menuCopy(_:)), keyEquivalent: "")
        copy.isEnabled = hasSelection
        menu.addItem(withTitle: "Paste", action: #selector(menuPaste(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Select All", action: #selector(menuSelectAll(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Clear", action: #selector(menuClear(_:)), keyEquivalent: "")
        for item in menu.items {
            item.target = self
        }
        return menu
    }

    @objc private func menuCopy(_ sender: Any?) { copySelection() }
    @objc private func menuPaste(_ sender: Any?) { paste() }
    @objc private func menuSelectAll(_ sender: Any?) { selectAll() }
    @objc private func menuClear(_ sender: Any?) { clear() }
}

/// SwiftTerm's view, with copy/paste and the context menu routed to the owning session view so
/// they honour its pasteboard (SwiftTerm's own pasteboard is internal and always `.general`).
final class HostedTerminalView: TerminalView {
    weak var owner: TerminalSessionView?

    override func copy(_ sender: Any) {
        owner?.copySelection()
    }

    override func paste(_ sender: Any) {
        owner?.paste()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        owner?.makeContextMenu()
    }
}
