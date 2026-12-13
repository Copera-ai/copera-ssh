import Darwin
import Foundation
@testable import SSHTransport
import Synchronization

enum TestSupport {
    /// Where SwiftPM put the test bundle, and next to it the helper executables.
    static var productsDirectory: String {
        if let dir = ProcessInfo.processInfo.environment["TERMIO_HELPERS_DIR"] { return dir }
        return Bundle(for: ScriptedResponder.self).bundleURL.deletingLastPathComponent().path
    }

    static var helpers: HelperLocator { HelperLocator(directory: productsDirectory) }

    /// A private, short root for sockets and session files (removed by the caller).
    static func makeRoot() -> TransportPaths {
        let base = NSTemporaryDirectory().hasSuffix("/") ? NSTemporaryDirectory() : NSTemporaryDirectory() + "/"
        let paths = TransportPaths(root: base + "tk" + Secrets.randomHex(bytes: 3))
        try? paths.prepare()
        return paths
    }

    static func processExists(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// Polls `condition` every 50 ms until it holds or `timeout` passes.
    static func eventually(timeout: Duration = .seconds(5), _ condition: @Sendable () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return await condition()
    }

    /// Runs the askpass helper with the given environment and arguments.
    static func runAskpass(_ args: [String], env: [String: String]) -> (Int32, String) {
        var environment = Spawner.baseEnvironment()
        environment.merge(env) { $1 }
        return Spawner.run(helpers.askpass, args, environment: environment)
    }
}

/// Answers prompts from a script and records what it was asked.
final class ScriptedResponder: PromptResponder {
    private let answer: @Sendable (AuthPrompt) -> String?
    private let decision: HostKeyDecision
    private let log = Mutex<[AuthPrompt]>([])
    private let hostKeys = Mutex<[UnknownHostKey]>([])

    init(hostKey decision: HostKeyDecision = .trustOnce, answer: @escaping @Sendable (AuthPrompt) -> String? = { _ in nil }) {
        self.answer = answer
        self.decision = decision
    }

    var prompts: [AuthPrompt] { log.withLock { $0 } }
    var hostKeyQuestions: [UnknownHostKey] { hostKeys.withLock { $0 } }

    func respond(to prompt: AuthPrompt) async -> String? {
        log.withLock { $0.append(prompt) }
        return answer(prompt)
    }

    func confirmHostKey(_ key: UnknownHostKey) async -> HostKeyDecision {
        hostKeys.withLock { $0.append(key) }
        return decision
    }
}
