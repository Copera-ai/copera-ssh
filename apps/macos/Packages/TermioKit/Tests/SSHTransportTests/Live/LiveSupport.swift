import CryptoKit
import Foundation
@testable import SSHTransport
import Synchronization
import Testing

/// Shared plumbing for the live suite against deploy/compose.dev.yml (sshd :2222, sshd-legacy :2223).
enum Live {
    static let enabled = ProcessInfo.processInfo.environment["TERMIO_LIVE_SSH"] == "1"
    static let host = "127.0.0.1"
    static let port = 2222
    static let legacyPort = 2223
    static let password = "termio-dev-pw"
    static let totpSecret = "JBSWY3DPEHPK3PXP"
    static let container = "termio-dev-sshd-1"

    /// A transport with its own private root and store.
    static func transport(store: InMemoryKnownHostsStore = InMemoryKnownHostsStore()) -> (OpenSSHTransport, TransportPaths) {
        let paths = TestSupport.makeRoot()
        return (OpenSSHTransport(helpers: TestSupport.helpers, knownHosts: store, paths: paths), paths)
    }

    /// Trusts the dev server's keys up front (a first connection that saves them).
    static func trustedStore(port: Int = port, user: String = "pw") async throws -> InMemoryKnownHostsStore {
        let store = InMemoryKnownHostsStore()
        let (transport, paths) = transport(store: store)
        defer { TransportPaths.remove(paths.root) }
        let session = try await transport.open(
            request(user: user, port: port, password: password, legacy: port == legacyPort, hostKey: .trustAndSave, startup: "exit")
        )
        let final = await session.waitUntilFinished()
        #expect(final == .closed(exitCode: 0), "\(final)")
        await transport.shutdown()
        return store
    }

    static func request(
        user: String, port: Int = port, host: String = host, password: String? = nil, identity: SessionIdentity? = nil,
        legacy: Bool = false, hostKey: HostKeyDecision = .trustOnce, startup: String? = nil,
        answer: @escaping @Sendable (AuthPrompt) -> String? = { _ in nil }, responder: ScriptedResponder? = nil
    ) -> ConnectionRequest {
        ConnectionRequest(
            host: host, port: port, username: user, password: password, identity: identity, startupCommand: startup,
            legacyAlgorithms: legacy, connectTimeout: 5, terminal: TerminalSettings(cols: 100, rows: 30),
            prompts: responder ?? ScriptedResponder(hostKey: hostKey, answer: answer)
        )
    }

    /// Pushes public keys to the dev sshd's `key` user.
    static func authorize(_ lines: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["docker", "exec", "-i", container, "authorize", "key"]
        process.environment = ["PATH": "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin"]
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        input.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    static func totp(at date: Date = Date()) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var bits = 0
        var value = 0
        var key: [UInt8] = []
        for char in totpSecret {
            guard let index = alphabet.firstIndex(of: char) else { continue }
            value = (value << 5) | index
            bits += 5
            if bits >= 8 {
                key.append(UInt8((value >> (bits - 8)) & 0xFF))
                bits -= 8
            }
        }
        var counter = UInt64(date.timeIntervalSince1970 / 30).bigEndian
        let message = withUnsafeBytes(of: &counter) { Data($0) }
        let mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: SymmetricKey(data: key)))
        let offset = Int(mac[19] & 0x0F)
        let code = (UInt32(mac[offset] & 0x7F) << 24 | UInt32(mac[offset + 1]) << 16 | UInt32(mac[offset + 2]) << 8 | UInt32(mac[offset + 3])) % 1_000_000
        return String(format: "%06u", code)
    }
}

/// Collects a session's PTY output.
final class OutputCollector: Sendable {
    private final class Buffer: Sendable {
        let text = Mutex<String>("")
    }

    private let buffer = Buffer()

    init(_ session: any Session) {
        let buffer = buffer
        let stream = session.output
        Task.detached {
            for await chunk in stream {
                buffer.text.withLock { $0 += lossyUTF8(chunk) }
            }
        }
    }

    var text: String { buffer.text.withLock { $0 } }

    func count(of needle: String) -> Int { text.components(separatedBy: needle).count - 1 }

    func waitFor(_ needle: String, timeout: Duration = .seconds(10)) async -> Bool {
        await TestSupport.eventually(timeout: timeout) { self.text.contains(needle) }
    }
}

extension Session {
    func waitForStage(_ predicate: @escaping @Sendable (SessionStage) -> Bool, timeout: Duration = .seconds(15)) async -> Bool {
        await TestSupport.eventually(timeout: timeout) { predicate(self.stage) }
    }
}
