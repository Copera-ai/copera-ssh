// Non-interactive self-tests. No synthetic input events: everything is driven through
// public SwiftTerm APIs (send(txt:), selectAll, snapshots) and the remote shell.
import AppKit
import SwiftTerm

@MainActor
final class Harness {
    let mode: String
    let metal: Bool
    let shotDir: String
    let session: TerminalSession
    let window: NSWindow
    var exitCode: Int32?? = .none
    private var lastSize: (Int, Int)?
    private var failures: [String] = []
    private let t0 = ContinuousClock.now

    init(mode: String, ptyKind: String, metal: Bool, shotDir: String) {
        self.mode = mode
        self.metal = metal
        self.shotDir = shotDir
        var options = TerminalOptions.default
        options.scrollback = 5000
        options.termName = "xterm-256color"
        let frame = NSRect(x: 0, y: 0, width: 900, height: 560)
        session = ptyKind == "local" ? LocalProcessSession(frame: frame, options: options)
                                     : OwnPTYSession(frame: frame, options: options)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable, .closable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "S4 \(mode) pty=\(ptyKind) metal=\(metal)"
        window.contentView = session.view
        Dracula.apply(to: session.view)
        session.onExit = { [weak self] code in self?.exitCode = .some(code) }
        session.onSizeChanged = { [weak self] c, r in self?.lastSize = (c, r) }
    }

    func log(_ s: String) { print("S4 \(s)"); fflush(stdout) }
    func check(_ ok: Bool, _ what: String) {
        log("\(ok ? "ok  " : "FAIL") \(what)")
        if !ok { failures.append(what) }
    }

    // MARK: - Run

    func run() async -> Bool {
        window.setFrameOrigin(NSPoint(x: 40, y: 80))
        window.orderFrontRegardless()            // visible, no app activation / focus steal
        do { try session.view.setUseMetal(metal) } catch { log("setUseMetal failed: \(error)") }
        log("window=\(window.windowNumber) metal=\(session.view.isUsingMetalRenderer) pty=\(session.label) mode=\(mode)")
        try? await Task.sleep(for: .milliseconds(150))

        let start = ContinuousClock.now
        do { try startSSH() } catch { check(false, "spawn ssh: \(error)"); return false }
        // Startup command typed programmatically (send(txt:)), proves the shell is ready.
        let ready = await sendAndWait("printf '__S4_%s__\\n' READY", marker: "__S4_READY__", timeout: .seconds(20))
        check(ready, "ssh login + startup command via send(txt:)")
        guard ready else { session.terminate(); return false }
        log("connect_ms=\(ms(ContinuousClock.now - start))")
        session.view.send(txt: "stty -echoctl; export LC_ALL=C.UTF-8 PS1='s4$ '; clear\r")
        try? await Task.sleep(for: .milliseconds(300))

        switch mode {
        case "resize": await testResize()
        case "heavy": await testHeavy()
        case "render": await testRender()
        case "exit": break
        default: await testResize(); await testRender(); await testHeavy()
        }
        await testExit()
        log("RESULT \(failures.isEmpty ? "PASS" : "FAIL \(failures)")")
        return failures.isEmpty
    }

    private func startSSH() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("s4-\(getpid())")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let askpass = tmp.appendingPathComponent("askpass.sh")
        try "#!/bin/sh\necho termio-dev-pw\n".write(to: askpass, atomically: true, encoding: .utf8)
        chmod(askpass.path, 0o700)
        let env: [String: String] = [   // explicit: nothing inherited, no SSH_AUTH_SOCK
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(), "USER": NSUserName(),
            "LOGNAME": NSUserName(), "LANG": "en_US.UTF-8", "TERM": "xterm-256color", "COLORTERM": "truecolor",
            "SSH_ASKPASS": askpass.path, "SSH_ASKPASS_REQUIRE": "force",
        ]
        try session.start(executable: "/usr/bin/ssh", arguments: [
            "-F", "none", "-p", "2222",
            "-o", "UserKnownHostsFile=\(tmp.appendingPathComponent("known_hosts").path)",
            "-o", "StrictHostKeyChecking=accept-new", "-o", "IdentityAgent=none", "-o", "IdentityFile=none",
            "-o", "PubkeyAuthentication=no", "-o", "LogLevel=ERROR", "pw@127.0.0.1",
        ], environment: env)
    }

    // MARK: - Helpers

    func screenText() -> [String] {
        let rows = session.view.terminalStateSnapshot().dimensions.rows
        return session.view.visibleRowsText(0..<rows)
    }

    /// Polls the parsed screen for `marker` (as a whole output line, not the echoed command).
    func waitFor(_ marker: String, timeout: Duration, poll: Duration = .milliseconds(5)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if screenText().contains(where: { $0.hasPrefix(marker) }) { return true }
            try? await Task.sleep(for: poll)
        }
        return false
    }

    func sendAndWait(_ cmd: String, marker: String, timeout: Duration = .seconds(10)) async -> Bool {
        session.view.send(txt: cmd + "\r")
        return await waitFor(marker, timeout: timeout)
    }

    func firstMatch(_ regex: Regex<(Substring, Substring, Substring)>) -> (Int, Int)? {
        for line in screenText().reversed() {
            if let m = line.firstMatch(of: regex), let a = Int(m.1), let b = Int(m.2) { return (a, b) }
        }
        return nil
    }

    func ms(_ d: Duration) -> Int { Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000) }

    func screenshot(_ name: String) async {
        try? await Task.sleep(for: .milliseconds(400))   // let the frame driver present
        let path = "\(shotDir)/\(name)-\(session.label)-metal\(metal ? 1 : 0).png"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l\(window.windowNumber)", path]
        do { try p.run(); p.waitUntilExit() } catch { log("screencapture failed: \(error)") }
        log("screenshot=\(path) status=\(p.terminationStatus)")
    }

    // MARK: - Tests

    func testResize() async {
        session.view.send(txt: "clear\r")
        let szRegex = /__S4_SZ[AB]_(\d+)x(\d+)__/
        let ok1 = await sendAndWait("printf '__S4_SZA_%s__\\n' \"$(stty size | tr ' ' x)\"", marker: "__S4_SZA_")
        let before = firstMatch(szRegex)
        let dims0 = session.view.terminalStateSnapshot().dimensions
        log("stty_before=\(before.map { "\($0.0)x\($0.1)" } ?? "nil") view=\(dims0.rows)x\(dims0.cols)")
        check(ok1 && before?.0 == dims0.rows && before?.1 == dims0.cols, "initial PTY size matches view")

        // Foreground remote process that only reports SIGWINCH.
        session.view.send(txt: "sh -c 'trap \"echo __S4_W\"\"INCH__; exit 0\" WINCH; sleep 10 & wait'\r")
        try? await Task.sleep(for: .milliseconds(400))
        lastSize = nil
        let resizeAt = ContinuousClock.now
        window.setContentSize(NSSize(width: 1180, height: 720))   // programmatic resize
        let winch = await waitFor("__S4_WINCH__", timeout: .seconds(5))
        log("winch_ms=\(ms(ContinuousClock.now - resizeAt)) sizeChanged=\(lastSize.map { "\($0.0)x\($0.1)" } ?? "nil")")
        check(winch, "window resize -> SIGWINCH reached remote foreground process")

        session.view.send(txt: "clear\r")
        let ok2 = await sendAndWait("printf '__S4_SZB_%s__\\n' \"$(stty size | tr ' ' x)\"", marker: "__S4_SZB_")
        let after = firstMatch(szRegex)
        let dims1 = session.view.terminalStateSnapshot().dimensions
        log("stty_after=\(after.map { "\($0.0)x\($0.1)" } ?? "nil") view=\(dims1.rows)x\(dims1.cols)")
        check(ok2 && after?.0 == dims1.rows && after?.1 == dims1.cols && dims1.cols > dims0.cols,
              "remote stty size follows window resize")
        await screenshot("resize")
    }

    func testHeavy() async {
        let blob = "/tmp/s4-blob-\(getpid())"
        _ = await sendAndWait("head -c 15000000 /dev/urandom | base64 -w 76 > \(blob); printf '__S4_%s__\\n' GEN",
                              marker: "__S4_GEN__", timeout: .seconds(30))
        let cases: [(String, String)] = [
            ("yes_2M_lines", "yes | head -n 2000000"),
            ("cat_base64_20MB", "cat \(blob)"),
        ]
        for (i, (name, cmd)) in cases.enumerated() {
            session.view.send(txt: "clear\r")
            try? await Task.sleep(for: .milliseconds(200))
            let bytes0 = session.bytesRead ?? 0
            let start = ContinuousClock.now
            let ok = await sendAndWait("\(cmd); printf '__S4_%s__\\n' H\(i)", marker: "__S4_H\(i)__",
                                       timeout: .seconds(180))
            let elapsed = ContinuousClock.now - start
            let mb = Double((session.bytesRead ?? bytes0) - bytes0) / 1_000_000
            log("heavy \(name) metal=\(metal) pty=\(session.label) ms=\(ms(elapsed))"
                + (session.bytesRead != nil ? String(format: " bytes_mb=%.1f mbps=%.1f", mb, mb / (Double(ms(elapsed)) / 1000)) : ""))
            check(ok, "heavy \(name) drained")
        }
        _ = await sendAndWait("rm -f \(blob); printf '__S4_%s__\\n' RM", marker: "__S4_RM__")
        // Scrollback limit: options.scrollback = 5000, then shrink at runtime.
        let all = session.view.terminalContentSnapshot(region: .all)?.rows.count ?? -1
        let rows = session.view.terminalStateSnapshot().dimensions.rows
        log("retained_rows=\(all) (scrollback 5000 + \(rows) screen rows)")
        check(all > 0 && all <= 5000 + rows, "scrollback limit honoured")
        session.view.changeScrollback(1000)
        let after = session.view.terminalContentSnapshot(region: .all)?.rows.count ?? -1
        log("retained_rows_after_changeScrollback(1000)=\(after)")
        check(after <= 1000 + rows, "changeScrollback trims history")
        await screenshot("heavy")
    }
}
