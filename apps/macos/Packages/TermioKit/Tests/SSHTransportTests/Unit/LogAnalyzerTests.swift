@testable import SSHTransport
import Testing

/// Log lines recorded in docs/spikes.md (S3, S5, S7) and apps/macos/Spikes/S3-known-hosts.
@Suite struct LogAnalyzerTests {
    func classify(_ lines: [String], authenticated: Bool = false, legacy: Bool = false, knownHosts: KnownHostsFile? = nil) -> SSHFailure {
        LogAnalyzer.classify(
            lines,
            .init(host: "127.0.0.1", port: 2222, wasAuthenticated: authenticated, legacyEnabled: legacy, knownHosts: knownHosts)
        )
    }

    @Test func stageMarkersInOrder() {
        let lines = [
            "debug1: Connecting to 127.0.0.1 [127.0.0.1] port 2222.",
            "debug1: Connection established.",
            "debug1: Remote protocol version 2.0, remote software version OpenSSH_10.0p2 Debian-7",
            "debug1: Server host key: ssh-ed25519 SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU",
            "debug1: Authentications that can continue: publickey,password,keyboard-interactive",
            "debug1: Next authentication method: password",
            "Authenticated to 127.0.0.1 ([127.0.0.1]:2222) using \"password\".",
            "debug1: Entering interactive session.",
            "debug1: Exit status 7",
        ]
        let events = lines.compactMap(LogAnalyzer.event(for:))
        #expect(events == [
            .stage(.connecting(address: "127.0.0.1")),
            .stage(.hostKey(keyType: "ED25519", fingerprint: "SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU")),
            .stage(.authenticating(method: nil)),
            .stage(.authenticating(method: "password")),
            .stage(.authenticated),
            .stage(.shell),
            .exitStatus(7),
        ])
    }

    @Test func muxLines() {
        #expect(LogAnalyzer.event(for: "debug1: auto-mux: Trying existing master at '/tmp/c'") == .muxAttempt)
        #expect(LogAnalyzer.event(for: "debug1: mux_client_request_session: master session id: 2") == .stage(.shell))
    }

    @Test func missingExitStatusIsNotAStatus() {
        // -1 = the server never sent one (dropped connection), not a remote exit code.
        #expect(LogAnalyzer.event(for: "debug1: Exit status -1") == nil)
        #expect(LogAnalyzer.event(for: "debug1: Exit status 255") == .exitStatus(255))
    }

    @Test func dns() {
        #expect(classify(["ssh: Could not resolve hostname nonexistent.invalid: nodename nor servname provided, or not known"]) == .dns(host: "127.0.0.1"))
    }

    @Test func refused() {
        #expect(classify(["ssh: connect to host 127.0.0.1 port 2299: Connection refused"]) == .refused(host: "127.0.0.1", port: 2222))
    }

    @Test func timeouts() {
        #expect(classify(["Connection timed out during banner exchange", "Connection to 127.0.0.1 port 2225 timed out"]) == .timeout)
        #expect(classify(["ssh: connect to host 10.255.255.1 port 22: Operation timed out"]) == .timeout)
    }

    @Test func authFailedAfterRetries() {
        let lines = ["Permission denied, please try again.", "Permission denied, please try again.", "pw@127.0.0.1: Permission denied (publickey,password)."]
        #expect(classify(lines) == .authFailed(methods: ["publickey", "password"]))
    }

    @Test func negotiationNamesTheMissingPiece() {
        let kex = "Unable to negotiate with 127.0.0.1 port 2223: no matching key exchange method found. "
            + "Their offer: diffie-hellman-group14-sha1,kex-strict-s-v00@openssh.com"
        #expect(classify([kex]) == .negotiation(what: "key exchange method", theirOffer: ["diffie-hellman-group14-sha1", "kex-strict-s-v00@openssh.com"]))
        let hostKey = "Unable to negotiate with 127.0.0.1 port 2223: no matching host key type found. Their offer: ssh-rsa"
        #expect(classify([hostKey]) == .negotiation(what: "host key type", theirOffer: ["ssh-rsa"]))
        let cipher = "Unable to negotiate with 127.0.0.1 port 2223: no matching cipher found. Their offer: aes128-cbc"
        #expect(classify([cipher]).suggestsLegacyAlgorithms)
    }

    @Test func noMutualSignatureAlgorithm() {
        let lines = ["debug1: send_pubkey_test: no mutual signature algorithm", "key@127.0.0.1: Permission denied (publickey)."]
        #expect(classify(lines) == .negotiation(what: "signature algorithm", theirOffer: []))
        #expect(classify(lines, legacy: true) == .authFailed(methods: ["publickey"]))
    }

    @Test func hostKeyChangedBanner() throws {
        let banner = """
        @@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
        @    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @
        @@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
        IT IS POSSIBLE THAT SOMEONE IS DOING SOMETHING NASTY!
        The fingerprint for the ED25519 key sent by the remote host is
        SHA256:NEWfingerprint+/abc.
        Please contact your system administrator.
        Add correct host key in /tmp/s/k to get rid of this message.
        Offending ED25519 key in /tmp/s/k:2
        Host key for [127.0.0.1]:2222 has changed and you have requested strict checking.
        Host key verification failed.
        """
        let stored = [
            KnownHostEntry(host: "127.0.0.1", port: 2222, keyType: "ssh-rsa", publicKey: "AAAA"),
            KnownHostEntry(host: "127.0.0.1", port: 2222, keyType: "ssh-ed25519", publicKey: "AAAAC3NzaC1lZDI1NTE5AAAAIA=="),
        ]
        let file = KnownHostsFile(path: "/tmp/s/k", host: "127.0.0.1", port: 2222, rendered: stored)
        guard case let .hostKeyChanged(change) = classify(banner.components(separatedBy: "\n"), knownHosts: file) else {
            Issue.record("not classified as a changed key")
            return
        }
        #expect(change.host == "[127.0.0.1]:2222")
        #expect(change.keyType == "ED25519")
        #expect(change.presentedFingerprint == "SHA256:NEWfingerprint+/abc")
        #expect(change.expectedFingerprint == stored[1].fingerprint)
        #expect(change.storedEntry == stored[1])
    }

    @Test func hostKeyRejected() {
        #expect(classify(["Host key verification failed."]) == .hostKeyRejected)
    }

    @Test func closedByRemoteFromPTYTail() {
        #expect(classify(["Connection to 127.0.0.1 closed by remote host."]) == .closedByRemote)
        #expect(classify(["anything"], authenticated: true) == .closedByRemote)
    }

    @Test func authenticatedSessionIgnoresRemoteText() {
        // Remote output in the PTY tail must not look like a connect failure.
        #expect(classify(["ssh: connect to host x port 1: Connection refused"], authenticated: true) == .closedByRemote)
    }

    @Test func keepaliveTimeout() {
        #expect(classify(["Timeout, server 127.0.0.1 not responding."], authenticated: true) == .keepaliveTimeout)
    }

    @Test func unknownFailureKeepsLastLines() {
        guard case let .other(code, lines) = classify(["weird"]) else {
            Issue.record("expected .other")
            return
        }
        #expect(code == 255)
        #expect(lines == ["weird"])
    }
}
