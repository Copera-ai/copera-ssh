import AppKit
@testable import TerminalKit
import Testing

@MainActor
@Suite("TerminalSessionView")
struct TerminalSessionViewTests {
    /// A private pasteboard so tests never touch the user's clipboard.
    private func makeView() -> (TerminalSessionView, NSPasteboard) {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("termio.tests.\(UUID().uuidString)"))
        return (TerminalSessionView(pasteboard: pasteboard), pasteboard)
    }

    @Test func outputReachesBuffer() async {
        let (view, board) = makeView()
        defer { board.releaseGlobally() }
        let io = FakeIO()
        view.attach(io)
        io.emit("hello\r\nworld")
        #expect(await eventually { view.visibleLines.prefix(2) == ["hello", "world"] })
    }

    @Test func attachReportsSizeAndResizeIsForwarded() async {
        let (view, board) = makeView()
        defer { board.releaseGlobally() }
        let io = FakeIO()
        view.attach(io)
        let size = view.terminalSize
        #expect(size.cols > 0 && size.rows > 0)
        #expect(io.resizes.first?.cols == size.cols)
        #expect(io.resizes.first?.rows == size.rows)

        view.sizeChanged(source: view.terminalView, newCols: 120, newRows: 40)
        #expect(io.resizes.last?.cols == 120)
        #expect(io.resizes.last?.rows == 40)
    }

    @Test func typedInputReachesWrite() async {
        let (view, board) = makeView()
        defer { board.releaseGlobally() }
        let io = FakeIO()
        view.attach(io)
        view.send(text: "ls -la\r")
        #expect(await eventually { io.writtenText == "ls -la\r" })

        view.send(source: view.terminalView, data: Array("x".utf8)[...])
        #expect(io.writtenText == "ls -la\rx")
    }

    @Test func streamFinishCallsOnOutputFinished() async {
        let (view, board) = makeView()
        defer { board.releaseGlobally() }
        let io = FakeIO()
        var finished = 0
        view.onOutputFinished = { finished += 1 }
        view.attach(io)
        io.emit("bye")
        io.finish()
        #expect(await eventually { finished == 1 })
        #expect(view.visibleLines.first == "bye")
    }

    @Test func detachSuppressesFinishAndDropsInput() async throws {
        let (view, board) = makeView()
        defer { board.releaseGlobally() }
        let io = FakeIO()
        var finished = false
        view.onOutputFinished = { finished = true }
        view.attach(io)
        view.detach()
        io.finish()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!finished)
        view.send(source: view.terminalView, data: Array("x".utf8)[...])
        #expect(io.writtenText.isEmpty)
    }

    @Test func reattachReplacesPreviousIO() async {
        let (view, board) = makeView()
        defer { board.releaseGlobally() }
        let first = FakeIO(), second = FakeIO()
        view.attach(first)
        view.attach(second)
        first.emit("stale")
        second.emit("fresh")
        #expect(await eventually { view.visibleLines.first == "fresh" })
        view.send(text: "k")
        #expect(await eventually { second.writtenText == "k" })
        #expect(first.writtenText.isEmpty)
    }

    @Test func clearEmptiesVisibleBuffer() async {
        let (view, board) = makeView()
        defer { board.releaseGlobally() }
        let io = FakeIO()
        view.attach(io)
        io.emit("line one\r\nline two")
        #expect(await eventually { view.visibleLines.first == "line one" })
        view.clear()
        #expect(view.visibleLines.allSatisfy { $0.isEmpty })
    }

    @Test func selectAllAndCopyUsesInjectedPasteboard() async {
        let (view, board) = makeView()
        defer { board.releaseGlobally() }
        let io = FakeIO()
        view.attach(io)
        #expect(!view.copySelection())
        io.emit("copy me")
        #expect(await eventually { view.visibleLines.first == "copy me" })
        view.selectAll()
        #expect(view.hasSelection)
        #expect(view.copySelection())
        #expect(board.string(forType: .string)?.contains("copy me") == true)
    }

    @Test func pasteIsBracketedWhenEnabled() async {
        let (view, board) = makeView()
        defer { board.releaseGlobally() }
        let io = FakeIO()
        view.attach(io)
        board.clearContents()
        board.setString("abc", forType: .string)
        view.paste()
        #expect(await eventually { io.writtenText == "abc" })

        io.emit("\u{1b}[?2004h")
        #expect(await eventually { view.terminalView.terminalStateSnapshot().bracketedPasteMode })
        view.paste()
        #expect(await eventually { io.writtenText == "abc\u{1b}[200~abc\u{1b}[201~" })
    }

    @Test func titleAndBellCallbacks() async {
        let (view, board) = makeView()
        defer { board.releaseGlobally() }
        let io = FakeIO()
        var title: String?
        var bells = 0
        view.onTitleChange = { title = $0 }
        view.onBell = { bells += 1 }
        view.attach(io)
        io.emit("\u{1b}]0;remote title\u{07}")
        #expect(await eventually { title == "remote title" })
        io.emit("\u{07}")
        #expect(await eventually { bells == 1 })
    }

    @Test func osc52CopyGoesToInjectedPasteboard() {
        let (view, board) = makeView()
        defer { board.releaseGlobally() }
        view.clipboardCopy(source: view.terminalView, content: Data("from remote".utf8))
        #expect(board.string(forType: .string) == "from remote")
    }

    @Test func contextMenuItems() async {
        let (view, board) = makeView()
        defer { board.releaseGlobally() }
        let menu = view.makeContextMenu()
        #expect(menu.items.map(\.title) == ["Copy", "Paste", "Select All", "Clear"])
        #expect(menu.items.first?.isEnabled == false)

        let io = FakeIO()
        view.attach(io)
        io.emit("x")
        #expect(await eventually { view.visibleLines.first == "x" })
        view.selectAll()
        #expect(view.makeContextMenu().items.first?.isEnabled == true)
    }
}
