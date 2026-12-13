// S4 spike entry point. S4_MODE=resize|heavy|render|exit|all, S4_PTY=own|local, S4_METAL=0|1,
// S4_SHOTS=<dir>. Exits 0 when every check passed.
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var harness: Harness?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let env = ProcessInfo.processInfo.environment
        let harness = Harness(mode: env["S4_MODE"] ?? "all",
                              ptyKind: env["S4_PTY"] ?? "own",
                              metal: env["S4_METAL"] == "1",
                              shotDir: env["S4_SHOTS"] ?? NSTemporaryDirectory())
        self.harness = harness
        Task { @MainActor in
            let passed = await harness.run()
            harness.window.close()
            exit(passed ? 0 : 1)
        }
        // Hard stop so a hung test never leaves the app (or ssh) running.
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) {
            print("S4 FAIL watchdog timeout"); harness.session.terminate(); exit(2)
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // no Dock icon, never becomes active / steals focus
app.run()
