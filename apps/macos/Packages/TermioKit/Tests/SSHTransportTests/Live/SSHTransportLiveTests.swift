import Darwin
import Foundation
@testable import SSHTransport
import Testing

/// Real ssh against the dev sshd. `TERMIO_LIVE_SSH=1 swift test --filter SSHTransportLiveTests`
/// after `docker compose -f deploy/compose.dev.yml up -d sshd sshd-legacy`.
@Suite(.serialized, .enabled(if: Live.enabled))
struct SSHTransportLiveTests {
    @Test func passwordHostSavesKeyAndRunsStartupOnce() async throws {
        let store = InMemoryKnownHostsStore()
        let (transport, paths) = Live.transport(store: store)
        defer { TransportPaths.remove(paths.root) }
        let responder = ScriptedResponder(hostKey: .trustAndSave)
        let session = try await transport.open(Live.request(
            user: "pw", password: Live.password, startup: "echo STARTUP-$((6*7)); exit 5", responder: responder
        ))
        let output = OutputCollector(session)
        let final = await session.waitUntilFinished()
        #expect(final == .closed(exitCode: 5), "\(final) \(session.logLines.suffix(5))")
        #expect(output.count(of: "STARTUP-42") == 1)
        // The vault password answered silently: no password prompt reached the UI.
        #expect(responder.prompts.isEmpty)
        #expect(responder.hostKeyQuestions.count == 1)
        #expect(responder.hostKeyQuestions.first?.host == "[127.0.0.1]:2222")
        let saved = await store.entries(host: Live.host, port: Live.port)
        #expect(saved.count == 1)
        #expect(saved.first?.fingerprint == responder.hostKeyQuestions.first?.fingerprint)
        await transport.shutdown()
    }

    @Test func knownHostConnectsWithoutPrompt() async throws {
        let store = try await Live.trustedStore()
        let (transport, paths) = Live.transport(store: store)
        defer { TransportPaths.remove(paths.root) }
        let responder = ScriptedResponder(hostKey: .reject)
        let session = try await transport.open(Live.request(user: "pw", password: Live.password, startup: "exit", responder: responder))
        #expect(await session.waitUntilFinished() == .closed(exitCode: 0))
        #expect(responder.hostKeyQuestions.isEmpty)
        #expect(session.logLines.contains { $0.contains("is known and matches") })
        await transport.shutdown()
    }

    @Test func trustOnceDoesNotSave() async throws {
        let store = InMemoryKnownHostsStore()
        let (transport, paths) = Live.transport(store: store)
        defer { TransportPaths.remove(paths.root) }
        let session = try await transport.open(Live.request(user: "pw", password: Live.password, hostKey: .trustOnce, startup: "exit"))
        #expect(await session.waitUntilFinished() == .closed(exitCode: 0))
        #expect(await store.allEntries.isEmpty)
        await transport.shutdown()
    }

    @Test(arguments: [SSHKeyGenerationType.ed25519, .rsa2048, .ecdsaP256])
    func keyFromMemoryThroughTheAgent(_ type: SSHKeyGenerationType) async throws {
        let key = try SSHPrivateKey.generate(type, comment: "termio-live-\(type)")
        try Live.authorize([key.authorizedKeysLine])
        let (transport, paths) = Live.transport()
        defer { TransportPaths.remove(paths.root) }
        let session = try await transport.open(Live.request(user: "key", identity: .key(key), startup: "echo KEY-OK; exit"))
        let output = OutputCollector(session)
        let final = await session.waitUntilFinished()
        #expect(final == .closed(exitCode: 0), "\(final) \(session.logLines.suffix(8))")
        #expect(await output.waitFor("KEY-OK"))
        #expect(session.logLines.contains { $0.contains("using \"publickey\"") })
        #expect(try await transport.agent.identities().contains(key.publicKeyBlob))
        await transport.shutdown()
    }

    @Test func passphraseKeyAsksAgainAfterAWrongPassphrase() async throws {
        let key = try SSHPrivateKey.generate(.ed25519, comment: "termio-live-pp")
        try Live.authorize([key.authorizedKeysLine])
        let parsed = try ParsedPrivateKey.parse(try key.openSSHText(passphrase: "correct horse"))
        #expect(parsed.isEncrypted)
        let (transport, paths) = Live.transport()
        defer { TransportPaths.remove(paths.root) }
        let responder = ScriptedResponder { prompt in
            guard case let .passphrase(_, retry) = prompt else { return nil }
            return retry ? "correct horse" : "wrong"
        }
        let session = try await transport.open(Live.request(
            user: "key", identity: try SessionIdentity.parsed(parsed), startup: "exit", responder: responder
        ))
        let final = await session.waitUntilFinished()
        #expect(final == .closed(exitCode: 0), "\(final) \(session.logLines.suffix(8))")
        #expect(responder.prompts == [.passphrase(keyPath: nil, isRetry: false), .passphrase(keyPath: nil, isRetry: true)])
        await transport.shutdown()
    }

    @Test func keyboardInteractiveTwoPrompts() async throws {
        let (transport, paths) = Live.transport()
        defer { TransportPaths.remove(paths.root) }
        let responder = ScriptedResponder { prompt in
            if case let .keyboardInteractive(_, _, label, _) = prompt, label.hasPrefix("Verification") { return Live.totp() }
            return nil
        }
        let session = try await transport.open(Live.request(user: "kbd", password: Live.password, startup: "exit", responder: responder))
        let final = await session.waitUntilFinished()
        #expect(final == .closed(exitCode: 0), "\(final) \(session.logLines.suffix(5))")
        // "Password:" came from the vault; only the code reached the UI.
        #expect(responder.prompts == [.keyboardInteractive(user: "kbd", host: "127.0.0.1", prompt: "Verification code:", isRetry: false)])
        await transport.shutdown()
    }

    @Test func changedHostKeyIsABlockingFailure() async throws {
        let fake = try SSHPrivateKey.generate(.ed25519)
        let stale = KnownHostEntry(host: Live.host, port: Live.port, keyType: "ssh-ed25519", publicKey: fake.publicKeyBlob.base64EncodedString())
        let store = InMemoryKnownHostsStore([stale])
        let (transport, paths) = Live.transport(store: store)
        defer { TransportPaths.remove(paths.root) }
        let responder = ScriptedResponder(hostKey: .trustAndSave)
        let session = try await transport.open(Live.request(user: "pw", password: Live.password, responder: responder))
        let final = await session.waitUntilFinished()
        guard case let .failed(.hostKeyChanged(change)) = final else {
            Issue.record("expected hostKeyChanged, got \(final)")
            return
        }
        #expect(change.keyType == "ED25519")
        #expect(change.expectedFingerprint == stale.fingerprint)
        #expect(change.presentedFingerprint.hasPrefix("SHA256:") && change.presentedFingerprint != stale.fingerprint)
        #expect(change.storedEntry == stale)
        #expect(responder.prompts.isEmpty && responder.hostKeyQuestions.isEmpty)
        #expect(await store.allEntries == [stale], "never auto-replaced")
        await transport.shutdown()
    }

    @Test func wrongPasswordFailsAfterRetries() async throws {
        let (transport, paths) = Live.transport()
        defer { TransportPaths.remove(paths.root) }
        let responder = ScriptedResponder { _ in "still-wrong" }
        let session = try await transport.open(Live.request(user: "pw", password: "wrong", responder: responder))
        let final = await session.waitUntilFinished()
        guard case let .failed(.authFailed(methods)) = final else {
            Issue.record("expected authFailed, got \(final)")
            return
        }
        // The server's list can be empty once it has given up ("Permission denied ().").
        #expect(methods.allSatisfy { ["publickey", "password", "keyboard-interactive"].contains($0) })
        // 3 attempts (NumberOfPasswordPrompts): the vault's, then two retries shown to the user.
        #expect(responder.prompts == Array(repeating: .password(user: "pw", host: "127.0.0.1", isRetry: true), count: 2))
        await transport.shutdown()
    }

    @Test func cancelAtPromptTerminatesSSH() async throws {
        let (transport, paths) = Live.transport()
        defer { TransportPaths.remove(paths.root) }
        let started = ContinuousClock.now
        let session = try await transport.open(Live.request(user: "pw"))
        #expect(await session.waitUntilFinished() == .failed(.cancelled))
        #expect(ContinuousClock.now - started < .seconds(5), "ssh must not re-ask after a cancel")
        await transport.shutdown()
    }

    @Test func rejectedHostKey() async throws {
        let (transport, paths) = Live.transport()
        defer { TransportPaths.remove(paths.root) }
        let session = try await transport.open(Live.request(user: "pw", password: Live.password, hostKey: .reject))
        #expect(await session.waitUntilFinished() == .failed(.hostKeyRejected))
        await transport.shutdown()
    }

    @Test func dnsFailure() async throws {
        let (transport, paths) = Live.transport()
        defer { TransportPaths.remove(paths.root) }
        let session = try await transport.open(Live.request(user: "pw", host: "nonexistent.invalid"))
        #expect(await session.waitUntilFinished() == .failed(.dns(host: "nonexistent.invalid")))
        await transport.shutdown()
    }

    @Test func refusedPort() async throws {
        let (transport, paths) = Live.transport()
        defer { TransportPaths.remove(paths.root) }
        let session = try await transport.open(Live.request(user: "pw", port: 2299))
        #expect(await session.waitUntilFinished() == .failed(.refused(host: Live.host, port: 2299)))
        await transport.shutdown()
    }

    @Test func legacyHostNeedsTheToggle() async throws {
        let (transport, paths) = Live.transport()
        defer { TransportPaths.remove(paths.root) }
        let first = try await transport.open(Live.request(user: "pw", port: Live.legacyPort, password: Live.password))
        let failure = await first.waitUntilFinished()
        guard case let .failed(.negotiation(what, offer)) = failure else {
            Issue.record("expected negotiation, got \(failure)")
            return
        }
        #expect(what == "key exchange method")
        #expect(offer.contains("diffie-hellman-group14-sha1"))
        #expect(failure.failure?.suggestsLegacyAlgorithms == true)
        let second = try await transport.open(Live.request(user: "pw", port: Live.legacyPort, password: Live.password, legacy: true, startup: "exit"))
        let final = await second.waitUntilFinished()
        #expect(final == .closed(exitCode: 0), "\(final) \(second.logLines.suffix(5))")
        #expect(second.logLines.contains { $0.contains("diffie-hellman-group14-sha1") })
        await transport.shutdown()
    }

    @Test func secondTabJoinsTheControlSocketWithoutAuth() async throws {
        let (transport, paths) = Live.transport()
        defer { TransportPaths.remove(paths.root) }
        let owner = try await transport.open(Live.request(user: "pw", password: Live.password))
        #expect(await owner.waitForStage { $0 == .shell })
        // No password, host keys rejected: only a mux client can get a shell.
        var request = Live.request(user: "pw", hostKey: .reject, startup: "echo MUX-$((40+2)); exit 3")
        request.multiplexing = .auto
        let joined = try await transport.open(request)
        let output = OutputCollector(joined)
        let final = await joined.waitUntilFinished()
        #expect(final == .closed(exitCode: 3), "\(final) \(joined.logLines.suffix(6))")
        #expect(output.count(of: "MUX-42") == 1)
        #expect(joined.logLines.contains { $0.contains("auto-mux: Trying existing master") })
        #expect(joined.controlPath == owner.controlPath)
        await transport.shutdown()
    }

    @Test func resizeReachesTheRemote() async throws {
        let (transport, paths) = Live.transport()
        defer { TransportPaths.remove(paths.root) }
        let session = try await transport.open(Live.request(user: "pw", password: Live.password))
        let output = OutputCollector(session)
        #expect(await session.waitForStage { $0 == .shell })
        session.write(Array("stty size | sed 's/^/SIZE=/'\n".utf8))
        #expect(await output.waitFor("SIZE=30 100"))
        session.resize(cols: 147, rows: 45)
        try await Task.sleep(for: .milliseconds(300))
        session.write(Array("stty size | sed 's/^/SIZE=/'\n".utf8))
        #expect(await output.waitFor("SIZE=45 147"))
        session.write(Array("exit 0\n".utf8))
        #expect(await session.waitUntilFinished() == .closed(exitCode: 0))
        await transport.shutdown()
    }
}
