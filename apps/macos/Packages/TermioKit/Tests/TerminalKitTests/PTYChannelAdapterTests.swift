import AppKit
import SSHTransport
@testable import TerminalKit
import Testing

extension FakeIO: PTYChannel {}

@MainActor
@Suite("PTYChannel adapter")
struct PTYChannelAdapterTests {
    @Test func sessionChannelDrivesTheView() async {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("termio.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let view = TerminalSessionView(pasteboard: pasteboard)
        let channel = FakeIO()
        view.attach(session: channel as any PTYChannel)
        #expect(channel.resizes.first?.cols == view.terminalSize.cols)
        channel.emit("from ssh")
        #expect(await eventually { view.visibleLines.first == "from ssh" })
        view.send(source: view.terminalView, data: Array("ls\r".utf8)[...])
        #expect(channel.writtenText == "ls\r")
    }
}
