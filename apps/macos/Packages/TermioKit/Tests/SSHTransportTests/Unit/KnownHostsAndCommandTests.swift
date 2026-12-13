import Foundation
@testable import SSHTransport
import Testing

@Suite struct KnownHostsTests {
    let ed = KnownHostEntry(host: "127.0.0.1", port: 2222, keyType: "ssh-ed25519", publicKey: "AAAAC3NzaC1lZDI1NTE5AAAAIA==")

    @Test func patternAlwaysCarriesTheNonDefaultPort() {
        #expect(ed.line == "[127.0.0.1]:2222 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA==")
        #expect(KnownHostEntry(host: "example.org", port: 22, keyType: "ssh-rsa", publicKey: "AAAA").hostPattern == "example.org")
    }

    @Test func displayTypes() {
        #expect(ed.displayKeyType == "ED25519")
        #expect(KnownHostEntry.displayName(forWireType: "ecdsa-sha2-nistp256") == "ECDSA")
        #expect(KnownHostEntry.displayName(forWireType: "ssh-rsa") == "RSA")
    }

    @Test func fingerprintMatchesSSHFormat() {
        #expect(ed.fingerprint.hasPrefix("SHA256:"))
        #expect(!ed.fingerprint.contains("="))
    }

    @Test func renderAndReadBackOnlyNewLines() throws {
        let dir = NSTemporaryDirectory() + "kh-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let file = try KnownHostsFile.render([ed], host: "127.0.0.1", port: 2222, to: dir + "/k")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(try String(contentsOfFile: file.path, encoding: .utf8) == ed.line + "\n")
        #expect(file.acceptedEntries().isEmpty)
        // What ssh appends after "yes".
        let handle = try #require(FileHandle(forWritingAtPath: file.path))
        handle.seekToEndOfFile()
        handle.write(Data("[127.0.0.1]:2222 ecdsa-sha2-nistp256 AAAAE2VjZHNh\n".utf8))
        try handle.close()
        #expect(file.acceptedEntries() == [KnownHostEntry(host: "127.0.0.1", port: 2222, keyType: "ecdsa-sha2-nistp256", publicKey: "AAAAE2VjZHNh")])
        #expect(file.entry(atLine: 1) == ed)
        #expect(file.entry(atLine: 2) == nil)
    }

    @Test func parseSkipsCommentsHashedAndMarkers() {
        let text = "# comment\n|1|abc|def ssh-rsa AAAA\n@revoked * ssh-rsa BBBB\nhost ssh-rsa CCCC comment\n\n"
        #expect(KnownHostsFile.parse(text, defaultHost: "h", port: 22) == [KnownHostEntry(host: "h", port: 22, keyType: "ssh-rsa", publicKey: "CCCC")])
    }

    @Test func inMemoryStore() async throws {
        let store = InMemoryKnownHostsStore()
        await store.save([ed, ed])
        #expect(await store.entries(host: "127.0.0.1", port: 2222) == [ed])
        #expect(await store.entries(host: "127.0.0.1", port: 22).isEmpty)
        await store.remove(host: "127.0.0.1", port: 2222, keyType: "ssh-rsa")
        #expect(await store.allEntries.count == 1)
        await store.remove(host: "127.0.0.1", port: 2222, keyType: nil)
        #expect(await store.allEntries.isEmpty)
    }
}

@Suite struct SSHCommandTests {
    func inputs(identity: Bool = false, legacy: [String] = [], multiplexing: Multiplexing = .owner) -> SSHCommand.Inputs {
        let request = ConnectionRequest(
            host: "127.0.0.1", port: 2222, username: "pw", keepalive: Keepalive(interval: 10, countMax: 2),
            terminal: TerminalSettings(term: "xterm-256color"), multiplexing: multiplexing, prompts: ScriptedResponder()
        )
        return SSHCommand.Inputs(
            request: request, knownHostsFile: "/s/k", logPath: "/s/l", askpass: "/App/Helpers/termio-askpass",
            askpassSocket: "/t/a1", askpassToken: "tok", agentSocket: identity ? "/t/g1" : nil,
            identityFile: identity ? "/s/id.pub" : nil, controlPath: "/t/c/abc", legacyOptions: legacy
        )
    }

    func options(_ args: [String]) -> [String] {
        zip(args, args.dropFirst()).filter { $0.0 == "-o" }.map(\.1)
    }

    @Test func isolatedFromUserConfig() {
        let command = SSHCommand.build(inputs())
        #expect(Array(command.arguments.prefix(2)) == ["-F", "none"])
        #expect(command.arguments.suffix(2) == ["--", "127.0.0.1"])
        let opts = options(command.arguments)
        for expected in ["UserKnownHostsFile=/s/k", "GlobalKnownHostsFile=/dev/null", "StrictHostKeyChecking=ask",
                         "IdentityAgent=none", "IdentityFile=none", "ServerAliveInterval=10", "ServerAliveCountMax=2",
                         "ControlMaster=yes", "ControlPersist=no", "ControlPath=/t/c/abc", "PermitLocalCommand=yes"] {
            #expect(opts.contains(expected), "missing \(expected)")
        }
        #expect(command.arguments.contains("-E"))
    }

    @Test func explicitKeySelectsOneAgentIdentity() {
        let opts = options(SSHCommand.build(inputs(identity: true)).arguments)
        #expect(opts.contains("IdentityAgent=/t/g1"))
        #expect(opts.contains("IdentitiesOnly=yes"))
        #expect(opts.contains("IdentityFile=/s/id.pub"))
        #expect(!opts.contains("IdentityFile=none"))
    }

    @Test func everyOptionAppearsOnce() {
        // ssh keeps the first value: a duplicate would silently ignore the later one.
        let names = options(SSHCommand.build(inputs(identity: true, legacy: ["-o", "Ciphers=+aes128-cbc"])).arguments)
            .map { $0.split(separator: "=")[0] }
        #expect(Set(names).count == names.count)
    }

    @Test func environmentIsExplicit() {
        let env = SSHCommand.build(inputs()).environment
        #expect(env["SSH_AUTH_SOCK"] == nil)
        #expect(env["DISPLAY"] == nil)
        #expect(env["SHELL"] == nil)
        #expect(env["SSH_ASKPASS_REQUIRE"] == "force")
        #expect(env["TERMIO_ASKPASS_TOKEN"] == "tok")
        #expect(env["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")
        #expect(env["TERM"] == "xterm-256color")
    }

    @Test func controlConnectionHasNoShell() {
        var control = inputs()
        control.noShell = true
        let command = SSHCommand.build(control)
        #expect(command.arguments.suffix(3) == ["-N", "--", "127.0.0.1"])
        #expect(options(command.arguments).contains("RequestTTY=no"))
        #expect(options(SSHCommand.build(inputs()).arguments).contains("RequestTTY=yes"))
    }

    @Test func localCommandQuoting() {
        #expect(SSHCommand.localCommand(askpass: "/A B/it's 100%/x") == "'/A B/it'\\''s 100%%/x' --event authenticated")
    }

    @Test func multiplexingOff() {
        let opts = options(SSHCommand.build(inputs(multiplexing: .off)).arguments)
        #expect(opts.contains("ControlMaster=no"))
        #expect(opts.contains("ControlPath=none"))
    }

    @Test func legacyOptionsOnlyListSupportedAlgorithms() {
        let supported: [String: Set<String>] = [
            "kex": ["diffie-hellman-group14-sha1"], "key": ["ssh-rsa"], "cipher": ["aes128-cbc", "aes256-cbc"], "mac": [],
        ]
        #expect(LegacyAlgorithms.options(supported: supported) == [
            "-o", "KexAlgorithms=+diffie-hellman-group14-sha1", "-o", "HostKeyAlgorithms=+ssh-rsa",
            "-o", "PubkeyAcceptedAlgorithms=+ssh-rsa", "-o", "Ciphers=+aes128-cbc,aes256-cbc",
        ])
    }

    @Test func systemSSHSupportsTheSpikeLegacySet() {
        let options = LegacyAlgorithms.options(supported: LegacyAlgorithms.supported())
        for needed in ["diffie-hellman-group14-sha1", "ssh-rsa", "aes128-cbc", "hmac-sha1"] {
            #expect(options.contains { $0.contains(needed) }, "ssh -Q lacks \(needed)")
        }
    }

    @Test func controlPathFitsTheSocketLimit() {
        let paths = TransportPaths.standard()
        let path = paths.controlPath(forKey: "user@a-very-long-host-name.example.org:2222")
        #expect(path.utf8.count <= TransportPaths.maxControlPathLength)
        #expect(path.hasPrefix(paths.root + "/c/"))
        #expect(path.split(separator: "/").last?.count == 16)
    }
}

@Suite struct ReconnectPolicyTests {
    @Test func backoffDoublesAndCaps() {
        let policy = ReconnectPolicy(initialDelay: .seconds(2), multiplier: 2, maxDelay: .seconds(10), maxAttempts: 5)
        #expect((1 ... 5).map { policy.delay(forAttempt: $0) } == [.seconds(2), .seconds(4), .seconds(8), .seconds(10), .seconds(10)])
        #expect(policy.delay(forAttempt: 6) == nil)
        #expect(policy.delay(forAttempt: 0) == nil)
    }

    @Test func onlyTransientFailuresReconnect() {
        let policy = ReconnectPolicy.standard
        #expect(policy.shouldReconnect(after: .keepaliveTimeout, attempt: 1))
        #expect(policy.shouldReconnect(after: .closedByRemote, attempt: 1))
        #expect(!policy.shouldReconnect(after: .authFailed(methods: []), attempt: 1))
        let changed = HostKeyChange(host: "h", keyType: "RSA", expectedFingerprint: nil, presentedFingerprint: "x")
        #expect(!policy.shouldReconnect(after: .hostKeyChanged(changed), attempt: 1))
        #expect(!ReconnectPolicy.never.shouldReconnect(after: .timeout, attempt: 1))
    }

    @Test func countdownTicksDown() async {
        var seen: [Int] = []
        for await second in ReconnectPolicy.countdown(.seconds(2), clock: ImmediateClock()) { seen.append(second) }
        #expect(seen == [2, 1, 0])
    }
}

/// A clock whose sleeps return at once.
struct ImmediateClock: Clock {
    typealias Duration = Swift.Duration
    var now: ContinuousClock.Instant { ContinuousClock.now }
    var minimumResolution: Duration { .zero }
    func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {}
}
