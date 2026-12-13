import AppKit
import SwiftTerm

// SwiftTerm calls these on the main actor. Public only because the protocol is.
extension TerminalSessionView: TerminalViewDelegate {
    public func send(source: TerminalView, data: ArraySlice<UInt8>) {
        io?.write(Array(data))
    }

    public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        io?.resize(cols: newCols, rows: newRows)
    }

    public func setTerminalTitle(source: TerminalView, title: String) {
        onTitleChange?(title)
    }

    public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    public func scrolled(source: TerminalView, position: Double) {}

    public func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    /// SwiftTerm already dropped the bell for `.none` and flashes for `.visual` after this call.
    public func bell(source: TerminalView, style: BellStyle) {
        if style.playsSound {
            source.playDefaultBell()
        }
        onBell?()
    }

    /// OSC 52 from the remote program.
    public func clipboardCopy(source: TerminalView, content: Data) {
        pasteboard.clearContents()
        pasteboard.setData(content, forType: .string)
    }
}
