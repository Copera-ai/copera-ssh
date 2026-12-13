import Darwin
import Foundation
@testable import SSHTransport
import Synchronization
import Testing

/// Local processes only (helper binaries, ssh-agent, /bin/sh on a PTY); no network.
@Suite(.serialized) struct AskpassServerTests {
    @Test func helperRoundTrip() throws {
        let paths = TestSupport.makeRoot()
        defer { TransportPaths.remove(paths.root) }
        let server = try AskpassServer(socketPath: paths.root + "/a")
        defer { server.stop() }
        let seen = Mutex<[String]>([])
        let token = server.register { request in
            seen.withLock { $0.append("\(request.prompt)|\(request.hint ?? "-")|\(request.event ?? "-")") }
            return request.prompt.contains("password") ? "s3cret" : nil
        }
        let env = ["TERMIO_ASKPASS_SOCK": server.socketPath, "TERMIO_ASKPASS_TOKEN": token]
        #expect(TestSupport.runAskpass(["pw@h's password: "], env: env) == (0, "s3cret\n"))
        // nil reply = cancel: exit 1, nothing printed.
        #expect(TestSupport.runAskpass(["Other: "], env: env) == (1, ""))
        #expect(TestSupport.runAskpass(["--event", "authenticated"], env: env) == (0, ""))
        var confirmEnv = env
        confirmEnv["SSH_ASKPASS_PROMPT"] = "confirm"
        _ = TestSupport.runAskpass(["Allow use of key?"], env: confirmEnv)
        #expect(seen.withLock { $0 } == ["pw@h's password: |-|-", "Other: |-|-", "|-|authenticated", "Allow use of key?|confirm|-"])
    }

    @Test func wrongOrRevokedTokenIsRejected() throws {
        let paths = TestSupport.makeRoot()
        defer { TransportPaths.remove(paths.root) }
        let server = try AskpassServer(socketPath: paths.root + "/a")
        defer { server.stop() }
        let token = server.register { _ in "x" }
        let bad = String(repeating: "0", count: 64)
        #expect(TestSupport.runAskpass(["p"], env: ["TERMIO_ASKPASS_SOCK": server.socketPath, "TERMIO_ASKPASS_TOKEN": bad]).0 == 1)
        server.unregister(token)
        #expect(TestSupport.runAskpass(["p"], env: ["TERMIO_ASKPASS_SOCK": server.socketPath, "TERMIO_ASKPASS_TOKEN": token]).0 == 1)
    }

    @Test func noAppMeansCancel() {
        #expect(TestSupport.runAskpass(["p"], env: ["TERMIO_ASKPASS_SOCK": "/nonexistent/a", "TERMIO_ASKPASS_TOKEN": "t"]).0 == 1)
        #expect(TestSupport.runAskpass(["p"], env: [:]).0 == 1)
    }

    @Test func socketIsPrivate() throws {
        let paths = TestSupport.makeRoot()
        defer { TransportPaths.remove(paths.root) }
        let server = try AskpassServer(socketPath: paths.root + "/a")
        var info = stat()
        #expect(stat(paths.root, &info) == 0 && info.st_mode & 0o777 == 0o700)
        server.stop()
        #expect(TestSupport.eventuallySync { access(server.socketPath, F_OK) != 0 })
    }
}

@Suite(.serialized) struct SSHAgentTests {
    @Test func addListRemoveStop() async throws {
        let paths = TestSupport.makeRoot()
        defer { TransportPaths.remove(paths.root) }
        let agent = SSHAgent(socketPath: paths.root + "/g")
        try await agent.start()
        let pids = await agent.processIDs
        #expect(TestSupport.processExists(pids.agent))
        let ed = try SSHPrivateKey.generate(.ed25519, comment: "t-ed")
        let rsa = try SSHPrivateKey.generate(.rsa2048, comment: "t-rsa")
        let ecdsa = try SSHPrivateKey.generate(.ecdsaP256, comment: "t-ec")
        for key in [ed, rsa, ecdsa] { try await agent.add(key) }
        #expect(Set(try await agent.identities()) == Set([ed.publicKeyBlob, rsa.publicKeyBlob, ecdsa.publicKeyBlob]))
        try await agent.remove(publicKeyBlob: rsa.publicKeyBlob)
        #expect(try await agent.identities().count == 2)
        try await agent.removeAll()
        #expect(try await agent.identities().isEmpty)
        await agent.stop()
        #expect(await TestSupport.eventually { !TestSupport.processExists(pids.agent) && !TestSupport.processExists(pids.lifeline) })
        #expect(access(paths.root + "/g", F_OK) != 0)
    }

    @Test func lifetimeConstraintExpires() async throws {
        let paths = TestSupport.makeRoot()
        defer { TransportPaths.remove(paths.root) }
        let agent = SSHAgent(socketPath: paths.root + "/g")
        defer { Task { await agent.stop() } }
        let key = try SSHPrivateKey.generate(.ed25519)
        try await agent.add(key, lifetime: .seconds(1))
        #expect(try await agent.identities() == [key.publicKeyBlob])
        #expect(await TestSupport.eventually(timeout: .seconds(4)) { (try? await agent.identities().isEmpty) == true })
    }

    @Test func restartsAfterTheAgentDies() async throws {
        let paths = TestSupport.makeRoot()
        defer { TransportPaths.remove(paths.root) }
        let agent = SSHAgent(socketPath: paths.root + "/g")
        try await agent.start()
        let first = await agent.processIDs.agent
        kill(first, SIGKILL)
        #expect(await TestSupport.eventually { !(await agent.isRunning) })
        try await agent.add(try SSHPrivateKey.generate(.ed25519))
        #expect(await agent.processIDs.agent != first)
        await agent.stop()
    }

    @Test func lifelineEndsTheAgentWhenTheCommandDies() async throws {
        // Simulates the app dying: the lifeline command exits; the agent notices within ~10 s.
        let paths = TestSupport.makeRoot()
        defer { TransportPaths.remove(paths.root) }
        let agent = SSHAgent(socketPath: paths.root + "/g")
        try await agent.start()
        let pids = await agent.processIDs
        kill(pids.lifeline, SIGKILL)
        #expect(await TestSupport.eventually(timeout: .seconds(15)) { !TestSupport.processExists(pids.agent) })
        #expect(access(paths.root + "/g", F_OK) != 0)
        await agent.stop()
    }
}

@Suite(.serialized) struct PTYProcessTests {
    final class Collector: Sendable {
        let bytes = Mutex<[UInt8]>([])
        let exit = Mutex<ProcessExit?>(nil)
        var text: String { lossyUTF8(bytes.withLock { $0 }) }
    }

    func spawn(_ script: String, collector: Collector, trampoline: Bool = true) throws -> PTYProcess {
        try PTYProcess(
            .init(executable: "/bin/sh", arguments: ["-c", script], environment: Spawner.baseEnvironment(), cols: 100, rows: 30,
                  trampoline: trampoline ? TestSupport.helpers.pty : nil),
            onOutput: { chunk in collector.bytes.withLock { $0 += chunk } },
            onExit: { exit in collector.exit.withLock { $0 = exit } }
        )
    }

    @Test func sizeExitCodeAndControllingTTY() async throws {
        let collector = Collector()
        _ = try spawn("stty size; tty >/dev/null && test -r /dev/tty && echo CTTY-OK; exit 3", collector: collector)
        #expect(await TestSupport.eventually { collector.exit.withLock { $0 } != nil })
        #expect(collector.exit.withLock { $0 } == .exited(3))
        #expect(collector.text.contains("30 100"))
        #expect(collector.text.contains("CTTY-OK"))
    }

    @Test func resizeDeliversSIGWINCH() async throws {
        let collector = Collector()
        let pty = try spawn("trap 'stty size; exit 0' WINCH; echo READY; while :; do sleep 0.05; done", collector: collector)
        #expect(await TestSupport.eventually { collector.text.contains("READY") })
        pty.resize(cols: 147, rows: 45)
        #expect(await TestSupport.eventually { collector.exit.withLock { $0 } != nil })
        #expect(collector.text.contains("45 147"))
    }

    @Test func inputReachesTheChild() async throws {
        let collector = Collector()
        let pty = try spawn("read line; echo \"GOT:$line\"", collector: collector)
        pty.write(Array("hello\n".utf8))
        #expect(await TestSupport.eventually { collector.exit.withLock { $0 } != nil })
        #expect(collector.text.contains("GOT:hello"))
    }

    @Test func signalTerminatesAndReaps() async throws {
        let collector = Collector()
        let pty = try spawn("sleep 30", collector: collector)
        let pid = pty.pid
        pty.signal(SIGTERM)
        #expect(await TestSupport.eventually { collector.exit.withLock { $0 } != nil })
        #expect(collector.exit.withLock { $0 } == .signaled(SIGTERM))
        // Reaped: the pid no longer exists (not even as a zombie).
        #expect(!TestSupport.processExists(pid))
    }
}

extension TestSupport {
    static func eventuallySync(timeout: TimeInterval = 3, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            usleep(20000)
        }
        return condition()
    }
}
