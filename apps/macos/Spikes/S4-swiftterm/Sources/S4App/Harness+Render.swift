import AppKit
import SwiftTerm

extension Harness {
    /// printf-safe and locale-independent: non-ASCII bytes become \xHH escapes.
    func printfEscaped(_ s: String) -> String {
        s.utf8.map { b in
            b >= 0x80 ? String(format: "\\x%02x", b) : (b == 0x25 ? "%%" : String(UnicodeScalar(b)))
        }.joined()
    }

    func testRender() async {
        session.view.send(txt: "clear\r")
        try? await Task.sleep(for: .milliseconds(200))
        let lines = [
            "ASCII  The quick brown fox | box: \u{250C}\u{2500}\u{2510} \u{2502}x\u{2502} \u{2514}\u{2500}\u{2518}",
            "CJK    \u{4E2D}\u{6587}\u{5B57}\u{7B26} \u{65E5}\u{672C}\u{8A9E} \u{D55C}\u{AD6D}\u{C5B4}|",
            "Emoji  \u{1F600}\u{1F680}\u{1F44D}\u{1F3FD} \u{1F1E7}\u{1F1F7} \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}|",
            "Accent cafe\u{0301} na\u{00EF}ve \u{00E7}\u{00E3}o \u{00C5}ngstr\u{00F6}m",
        ]
        for line in lines { session.view.send(txt: "printf '\(printfEscaped(line))\\n'\r") }
        // 24-bit gradient + 256-colour strip + SGR styles + the 16 Dracula ANSI colours.
        session.view.send(txt: "for i in $(seq 0 3 255); do printf '\\e[48;2;%d;%d;%dm ' $i $((255-i)) 160; done; printf '\\e[0m\\n'\r")
        session.view.send(txt: "for i in $(seq 16 231); do printf '\\e[48;5;%dm ' $i; done; printf '\\e[0m\\n'\r")
        session.view.send(txt: "for i in 0 1 2 3 4 5 6 7; do printf '\\e[3%dm\\u2588\\u2588\\e[9%dm\\u2588\\u2588' $i $i; done; printf '\\e[0m \\e[1mbold\\e[0m \\e[3mitalic\\e[0m \\e[4munder\\e[0m \\e[9mstrike\\e[0m\\n'\r")
        let done = await sendAndWait("printf '__S4_%s__\\n' RENDER", marker: "__S4_RENDER__")
        check(done, "render script printed")

        // Width checks from the cell model.
        if let snap = session.view.terminalContentSnapshot(region: .viewport) {
            let rows = snap.rows
            func cells(_ prefix: String) -> [TerminalCellSnapshot] {
                rows.first(where: { $0.text.hasPrefix(prefix) })?.cells ?? []
            }
            let cjk = cells("CJK").first { $0.text == "\u{4E2D}" }
            check(cjk?.width == 2, "CJK cell width 2 (got \(cjk?.width ?? -1))")
            let emoji = cells("Emoji").first { $0.text == "\u{1F600}" }
            check(emoji?.width == 2, "emoji cell width 2 (got \(emoji?.width ?? -1))")
            let zwj = cells("Emoji").first { $0.text.unicodeScalars.contains("\u{200D}") }
            log("zwj_family_cell=\(zwj.map { "\"\($0.text)\" w=\($0.width)" } ?? "split into separate cells")")
            let flag = cells("Emoji").first { $0.text == "\u{1F1E7}\u{1F1F7}" }
            log("flag_cell=\(flag.map { "w=\($0.width)" } ?? "split")")
            let combining = cells("Accent").first { $0.text == "e\u{0301}" }
            check(combining?.width == 1, "combining accent kept in one cell")
            let trueColor = rows.flatMap(\.cells).contains {
                if case .trueColor = $0.attribute.bg { return true } else { return false }
            }
            check(trueColor, "24-bit SGR stored as trueColor attribute")
        } else {
            check(false, "content snapshot available")
        }

        // Mouse reporting: the remote enables it (no vim/htop in the container), we read the state.
        check(session.view.currentMouseMode == .off, "mouse mode off by default")
        _ = await sendAndWait("printf '\\e[?1000h\\e[?1006h__S4_%s__\\n' M1", marker: "__S4_M1__")
        let m1 = session.view.currentMouseMode
        let in1 = session.view.terminalInputStateSnapshot()?.mouseMode
        log("mouse_after_1000h=\(m1) inputSnapshot=\(String(describing: in1))")
        check(m1 != .off, "remote DECSET 1000 enables mouse reporting")
        _ = await sendAndWait("printf '\\e[?1003h__S4_%s__\\n' M2", marker: "__S4_M2__")
        log("mouse_after_1003h=\(session.view.currentMouseMode)")
        _ = await sendAndWait("printf '\\e[?1003l\\e[?1000l\\e[?1006l__S4_%s__\\n' M3", marker: "__S4_M3__")
        check(session.view.currentMouseMode == .off, "DECRST turns mouse reporting off")

        // Programmatic selection.
        session.view.selectAll()
        let selected = session.view.getSelection() ?? ""
        check(selected.contains("__S4_RENDER__") && selected.contains("\u{4E2D}\u{6587}"),
              "selectAll + getSelection returns buffer text (\(selected.count) chars)")
        session.view.selectNone()

        // IME: NSTextInputClient conformance is a static fact; check it at runtime too.
        let ime = (session.view as AnyObject) is any NSTextInputClient
        check(ime, "TerminalView conforms to NSTextInputClient")
        log("hasMarkedText=\(session.view.hasMarkedText())")
        await screenshot("render")
    }

    func testExit() async {
        session.view.send(txt: "exit 3\r")
        let deadline = ContinuousClock.now + .seconds(10)
        while exitCode == nil && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        log("exit_code=\(String(describing: exitCode.flatMap { $0 }))")
        check(exitCode == .some(.some(3)), "process exit detected with remote exit status 3")
    }
}
