#if DEBUG
import Foundation
import Observation
import SSHTransport
import TerminalKit
import TermioCore

/// Session debug commands (no server needed; a fake connection drives the real screen):
///
///     connstate connecting|hostkey|password|passwordRetry|passphrase|kbd|username|failed|
///               failedLegacy|hostKeyChanged|toast|terminal
///     settings      opens the Settings window
///     closeTabs     closes every session tab
///
/// `connstate` opens a new session tab on the first seeded host (Edit host works) with
/// invented RFC 5737 addresses and random fingerprints.
extension DebugChannelNSView {
    func runSession(_ verb: String, _ arg: String, model: AppModel) -> Bool {
        switch verb {
        case "connstate":
            guard let manager = model.seams.sessionContent as? SessionManager else { return true }
            DebugSessions.open(arg, model: model, manager: manager)
        case "settings":
            // `settings [account|terminal|updates]`
            if !arg.isEmpty { UserDefaults.standard.set(arg, forKey: "settings.tab") }
            model.openSettings?()
        case "closeTabs":
            for tab in model.tabs.tabs { model.closeTab(tab.id) }
        default:
            return false
        }
        return true
    }
}

@MainActor
enum DebugSessions {
    static let address = "192.0.2.55"

    static func open(_ state: String, model: AppModel, manager: SessionManager) {
        let snapshot = model.snapshot
        let host = snapshot.hosts.values.sorted { $0.displayName < $1.displayName }.first
        var plan = host.map { ConnectionPlan.forHost($0, in: snapshot) } ?? .forQuickConnect(QuickConnectTarget(username: "ops", address: address))
        plan.address = address
        if plan.username == nil { plan.username = "ops" }
        if plan.key == nil { plan.key = snapshot.keys.values.first }
        let target: SessionTarget = host.map { .host(vault: $0.vaultID, host: $0.id) } ?? .quickConnect(QuickConnectTarget(address: address))
        let tab = model.tabs.open(target, title: host?.displayName ?? "demo-host")
        let runtime = manager.makeRuntime(tab: tab, target: target, host: host, tabs: model.tabs)
        let fake = FakeConnection()
        fake.logLines = sampleLog
        manager.register(runtime)
        let user = plan.username ?? "ops"

        switch state {
        case "username":
            plan.username = nil
            runtime.installForDebug(driver: fake, plan: plan, problem: .missingUsername)
            return
        case "toast", "terminal":
            fake.stage = state == "toast" ? .failed(.closedByRemote) : .shell
            runtime.installForDebug(driver: fake, plan: plan, hadShell: true)
            runtime.terminal.attach(FakeTerminalIO(text: banner(user: user)))
            if state == "toast" { fake.runCountdown(from: 7) }
            return
        default:
            break
        }

        fake.stage = stage(for: state)
        runtime.installForDebug(driver: fake, plan: plan)
        if let question = question(for: state, user: user) {
            Task { _ = await runtime.broker.ask(question) }
        }
    }

    private static func stage(for state: String) -> SessionStage {
        switch state {
        case "hostkey": .hostKey(keyType: "ED25519", fingerprint: fingerprint())
        case "password", "passwordRetry", "kbd": .authenticating(method: "password")
        case "passphrase": .authenticating(method: "publickey")
        case "failed": .failed(.dns(host: "db-primary.example.com"))
        case "failedLegacy": .failed(.negotiation(what: "host key type", theirOffer: ["ssh-rsa", "ssh-dss"]))
        case "hostKeyChanged":
            .failed(.hostKeyChanged(HostKeyChange(
                host: address, keyType: "ED25519", expectedFingerprint: fingerprint(), presentedFingerprint: fingerprint()
            )))
        default: .connecting(address: address)
        }
    }

    private static func question(for state: String, user: String) -> PromptBroker.Question? {
        switch state {
        case "hostkey": .hostKey(UnknownHostKey(host: address, keyType: "ED25519", fingerprint: fingerprint()))
        case "password": .auth(.password(user: user, host: address, isRetry: false))
        case "passwordRetry": .auth(.password(user: user, host: address, isRetry: true))
        case "passphrase": .auth(.passphrase(keyPath: nil, isRetry: false))
        case "kbd": .auth(.keyboardInteractive(user: user, host: address, prompt: "Verification code:", isRetry: false))
        default: nil
        }
    }

    /// A random, well-formed `SHA256:` fingerprint (never a real key's).
    static func fingerprint() -> String {
        let bytes = (0 ..< 32).map { _ in UInt8.random(in: 0 ... 255) }
        return "SHA256:" + Data(bytes).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    static let sampleLog = [
        "debug1: Connecting to \(address) [\(address)] port 22.",
        "debug1: Connection established.",
        "debug1: Local version string SSH-2.0-OpenSSH",
        "debug1: Authenticating to \(address):22",
        "debug1: SSH2_MSG_KEXINIT sent",
    ]

    static func banner(user: String) -> String {
        let prompt = "\u{1b}[1;32m\(user)@demo\u{1b}[0m:\u{1b}[1;34m~\u{1b}[0m$ "
        let lines = [
            "Welcome to a demo server (no connection).",
            "",
            "Last login: Mon Dec 14 09:12:44 2026 from 198.51.100.7",
            prompt + "uptime",
            " 09:13:02 up 12 days,  3:41,  1 user,  load average: 0.08, 0.05, 0.01",
            prompt + "ls",
            "\u{1b}[1;34mapp\u{1b}[0m  \u{1b}[1;34mbackups\u{1b}[0m  \u{1b}[1;32mdeploy.sh\u{1b}[0m  "
                + "docker-compose.yml  \u{1b}[1;34mlogs\u{1b}[0m  README.md",
            prompt + "df -h /",
            "Filesystem      Size  Used Avail Use% Mounted on",
            "/dev/vda1        79G   23G   53G  31% /",
            prompt + "systemctl is-active nginx postgresql",
            "\u{1b}[32mactive\u{1b}[0m",
            "\u{1b}[32mactive\u{1b}[0m",
            prompt,
        ]
        return lines.joined(separator: "\r\n")
    }
}

/// Drives the session screen without ssh.
@MainActor
@Observable
final class FakeConnection: ConnectionDriving {
    var stage: SessionStage?
    var logLines: [String] = []
    var reconnectCountdown: Int?
    @ObservationIgnored private var countdown: Task<Void, Never>?

    func connect() { stage = .connecting(address: DebugSessions.address) }
    func reconnect() { cancelReconnect(); connect() }
    func cancelReconnect() { countdown?.cancel(); reconnectCountdown = nil }
    func disconnect() async { cancelReconnect(); stage = .closed(exitCode: nil) }
    func enableLegacyAlgorithmsAndRetry() { connect() }
    func replaceHostKeyAndReconnect() async { connect() }

    /// Counts down to 1 and holds there (stable screenshots).
    func runCountdown(from seconds: Int) {
        reconnectCountdown = seconds
        countdown = Task { [weak self] in
            while let value = self?.reconnectCountdown, value > 1 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.reconnectCountdown = value - 1
            }
        }
    }
}

/// Feeds fixed text to the terminal; input is ignored.
struct FakeTerminalIO: TerminalIO {
    let output: AsyncStream<[UInt8]>
    /// Kept so the stream stays open: the fake session never ends on its own.
    private let continuation: AsyncStream<[UInt8]>.Continuation

    init(text: String) {
        let (stream, continuation) = AsyncStream.makeStream(of: [UInt8].self)
        continuation.yield(Array(text.utf8))
        output = stream
        self.continuation = continuation
    }

    func write(_: [UInt8]) {}
    func resize(cols _: Int, rows _: Int) {}
}
#endif
