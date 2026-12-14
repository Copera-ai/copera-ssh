import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing
import VaultCrypto

/// Two-member end-to-end harness against the real local API (Phase 7 verification). Gated by
/// `TERMIO_LIVE_API=1`; starts nothing itself. See `docs/sync.md` § Live harness for the commands.
/// Sign-in uses Copera tokens minted elsewhere (no browser), three grants of two members that
/// have no keys yet: `TERMIO_LIVE_ACCESS_TOKEN` / `TERMIO_LIVE_REFRESH_TOKEN` (member A),
/// `TERMIO_LIVE_A2_ACCESS_TOKEN` / `TERMIO_LIVE_A2_REFRESH_TOKEN` (a second grant of A, its second
/// device) and `TERMIO_LIVE_B_ACCESS_TOKEN` / `TERMIO_LIVE_B_REFRESH_TOKEN` (member B).
/// Optional: `TERMIO_LIVE_API_ORIGIN` (the Copera origin, default `http://127.0.0.1:8081`) and
/// `TERMIO_LIVE_MONGO_URI` (the Copera backend's database; when set, the stored documents are dumped
/// and checked for plaintext markers).
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TERMIO_LIVE_API"] == "1"))
struct LiveHarnessTests {
    nonisolated static let origin = URL(string: ProcessInfo.processInfo.environment["TERMIO_LIVE_API_ORIGIN"] ?? "http://127.0.0.1:8081")

    /// One minted grant from the environment (`TERMIO_LIVE[_<prefix>]_ACCESS_TOKEN` / `_REFRESH_TOKEN`).
    static func tokens(_ prefix: String?) throws -> (access: String, refresh: String) {
        let environment = ProcessInfo.processInfo.environment
        let base = ["TERMIO_LIVE", prefix].compactMap(\.self).joined(separator: "_")
        let access = try #require(environment["\(base)_ACCESS_TOKEN"], "missing \(base)_ACCESS_TOKEN")
        let refresh = try #require(environment["\(base)_REFRESH_TOKEN"], "missing \(base)_REFRESH_TOKEN")
        return (access, refresh)
    }

    /// Signs `device` in with the minted grant `prefix`.
    static func signIn(_ device: LiveDevice, tokens prefix: String?) async throws {
        let grant = try tokens(prefix)
        try await device.session.signIn(accessToken: grant.access, refreshToken: grant.refresh)
    }

    /// One app install against the live API, with a switch that cuts its network.
    struct LiveDevice {
        let api: APIClient
        let keyStore: InMemoryKeyStore
        let session: AccountSession
        let network: OfflineSwitch

        var repo: SyncedVaultRepository {
            get async throws { try #require(await session.repository) }
        }

        func sync() async throws { try await repo.syncNow() }

        static func make(name: String) -> LiveDevice {
            let network = OfflineSwitch()
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [OfflineURLProtocol.self] + (configuration.protocolClasses ?? [])
            configuration.httpAdditionalHeaders = [OfflineURLProtocol.header: network.id]
            let api = APIClient(
                configuration: APIConfiguration(origin: LiveHarnessTests.origin), tokenStore: InMemoryTokenStore(),
                session: URLSession(configuration: configuration)
            )
            let keyStore = InMemoryKeyStore()
            let options = AccountSession.Options(
                cacheDirectory: nil, deviceName: name, appVersion: "live-harness", preferSecureEnclave: false,
                pollInterval: .milliseconds(200)
            )
            return LiveDevice(api: api, keyStore: keyStore, session: AccountSession(api: api, keyStore: keyStore, options: options), network: network)
        }
    }

    static func waitUntil(_ what: String, timeout: Duration = .seconds(30), _ condition: @MainActor () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        Issue.record("timed out waiting for \(what)")
        throw CancellationError()
    }

    static func groups(_ confirmation: RecoveryKeyConfirmation) -> [Int: String] {
        let parts = confirmation.recoveryKey.split(separator: "-").map(String.init)
        return Dictionary(uniqueKeysWithValues: confirmation.groupsToConfirm.map { ($0, parts[$0]) })
    }

    static func account(tokens prefix: String?, name: String) async throws -> LiveDevice {
        let device = LiveDevice.make(name: "\(name) Mac")
        try await signIn(device, tokens: prefix)
        #expect(await device.session.state == .needsKeySetup)
        let confirmation = try await device.session.beginAccountSetup()
        try await device.session.completeAccountSetup(confirmedGroups: groups(confirmation))
        try await device.sync()
        return device
    }

    // swiftlint:disable:next function_body_length
    @Test func twoUsersShareRotateAndLeaveNoPlaintextOnTheServer() async throws {
        let run = String(UInt32.random(in: .min ... .max), radix: 36)
        let marker = "LIVE-PLAINTEXT-\(run)"

        // 1. Two members; a second device for A, approved by pairing (SAS on both sides).
        let alice = try await Self.account(tokens: nil, name: "Alice")
        let bob = try await Self.account(tokens: "B", name: "Bob")
        let alice2 = LiveDevice.make(name: "Alice Laptop")
        try await Self.signIn(alice2, tokens: "A2")
        #expect(await alice2.session.state == .needsDeviceApproval)
        let request = alice2.session.makePairingRequest()
        request.start()
        try await Self.waitUntil("pairing request") { try await !alice.session.openPairingRequests().isEmpty }
        let incoming = try #require(try await alice.session.openPairingRequests().first)
        let approval = alice.session.makePairingApproval(for: incoming)
        approval.start()
        try await Self.waitUntil("pairing codes") {
            if case .confirm = approval.state, case .showCode = request.state { return true }
            return false
        }
        guard case let .confirm(approverCode, _) = approval.state, case let .showCode(requesterCode) = request.state else { return }
        #expect(approverCode == requesterCode)
        await approval.approve()
        try await Self.waitUntil("paired") { request.state == .approved }
        try await alice2.sync()

        // 2. Shared vault, B added as a person (access principal); A's app grants B on sync
        //    (TOFU pin), then both verify security codes (commit-then-reveal) to upgrade the pins.
        let shared = try await alice.repo.createSharedVault(name: "Live \(run)")
        let bobId = try #require(await bob.session.user?.userId)
        try await alice.repo.addAccess(.user, id: bobId, role: .editor, to: shared.id)
        try await alice.sync()
        try await bob.sync()
        let verification = try await alice.repo.startVerification(with: bobId, in: shared.id)
        let bobVerification = try #require(try await bob.repo.verifications().incoming.first { $0.id == verification.id })
        let initiatorFlow = try await alice.repo.verificationFlow(for: verification)
        let responderFlow = try await bob.repo.verificationFlow(for: bobVerification)
        initiatorFlow.pollInterval = .milliseconds(200)
        responderFlow.pollInterval = .milliseconds(200)
        initiatorFlow.start()
        await responderFlow.accept()
        try await Self.waitUntil("security codes") {
            if case .showCode = initiatorFlow.state, case .showCode = responderFlow.state { return true }
            return false
        }
        guard case let .showCode(initiatorCode) = initiatorFlow.state, case let .showCode(responderCode) = responderFlow.state else {
            return
        }
        #expect(initiatorCode == responderCode)
        await initiatorFlow.confirmCodesMatch()
        await responderFlow.confirmCodesMatch()
        try await Self.waitUntil("verified") { initiatorFlow.state == .completed && responderFlow.state == .completed }
        try await bob.sync()
        #expect(try await bob.repo.vaults().contains { $0.id == shared.id })
        let bobReadOnly = try await bob.repo.status(of: shared.id)?.readOnly
        #expect(bobReadOnly == false)

        // 3. Every kind written on A appears decrypted on B and on A's second device.
        let key = KeyItem(vaultID: shared.id, label: "deploy key", keyType: "ssh-ed25519",
                          privateKey: "-----BEGIN OPENSSH PRIVATE KEY-----\n\(marker)-key\n-----END OPENSSH PRIVATE KEY-----",
                          publicKey: "ssh-ed25519 AAAA \(marker)-pub")
        let group = HostGroup(vaultID: shared.id, name: "\(marker)-group", username: "deploy")
        let host = TermioCore.Host(vaultID: shared.id, address: "\(marker).example.com", label: "web", password: "\(marker)-password",
                                   keyID: key.id, parentID: group.id, tags: ["\(marker)-tag"])
        let known = KnownHost(vaultID: shared.id, hostPattern: "\(marker).example.com", keyType: "ssh-ed25519", publicKey: "AAAAC3Nza\(run)")
        try await alice.repo.save(.key(key))
        try await alice.repo.save(.group(group))
        try await alice.repo.save(.host(host))
        try await alice.repo.save(.knownHost(known))
        try await alice.sync()
        try await bob.sync()
        try await alice2.sync()
        for device in [bob, alice2] {
            let snapshot = try await device.repo.snapshot(of: shared.id)
            #expect(snapshot.hosts[host.id]?.password == "\(marker)-password")
            #expect(snapshot.keys[key.id]?.privateKey == key.privateKey)
            #expect(snapshot.groups[group.id]?.name == group.name)
            #expect(snapshot.knownHosts[known.id]?.publicKey == known.publicKey)
        }
        let bobHost = TermioCore.Host(vaultID: shared.id, address: "bob.example.com", label: "\(marker)-bob")
        try await bob.repo.save(.host(bobHost))
        try await bob.sync()
        try await alice.sync()
        #expect(try await alice.repo.snapshot(of: shared.id).hosts[bobHost.id]?.label == "\(marker)-bob")

        // 4. Offline edits on both sides, then a conflict on the same host (different fields).
        alice.network.isOffline = true
        bob.network.isOffline = true
        var aliceEdit = try #require(try await alice.repo.snapshot(of: shared.id).hosts[host.id])
        aliceEdit.comment = "edited by alice"
        try await alice.repo.save(.host(aliceEdit))
        var bobEdit = try #require(try await bob.repo.snapshot(of: shared.id).hosts[host.id])
        bobEdit.port = 2201
        try await bob.repo.save(.host(bobEdit))
        try await alice.sync()
        let pending = try await alice.repo.status(of: shared.id)?.pendingChanges ?? 0
        #expect(pending > 0)
        alice.network.isOffline = false
        bob.network.isOffline = false
        try await alice.sync()
        try await bob.sync()
        try await alice.sync()
        let merged = try #require(try await alice.repo.snapshot(of: shared.id).hosts[host.id])
        #expect(merged.comment == "edited by alice")
        #expect(merged.port == 2201)
        #expect(try await bob.repo.snapshot(of: shared.id).hosts[host.id]?.comment == "edited by alice")

        // 5. B queues an edit offline, A removes B: rotation; B loses access to new items and
        //    its pending edit surfaces as "no longer have access".
        bob.network.isOffline = true
        var bobPending = bobEdit
        bobPending.label = "\(marker)-orphan"
        try await bob.repo.save(.host(bobPending))
        try await alice.repo.removeAccess(.user, id: bobId, from: shared.id)
        let keyVersion = try await alice.repo.info(of: shared.id)?.keyVersion
        #expect(keyVersion == 2)
        let afterRemoval = TermioCore.Host(vaultID: shared.id, address: "after.example.com", label: "\(marker)-after")
        try await alice.repo.save(.host(afterRemoval))
        try await alice.sync()
        try await alice2.sync()
        #expect(try await alice2.repo.snapshot(of: shared.id).hosts[afterRemoval.id] != nil)
        bob.network.isOffline = false
        try await bob.sync()
        #expect(try await !bob.repo.vaults().contains { $0.id == shared.id })
        await #expect(throws: (any Error).self) { try await bob.api.changes(vaultId: shared.id.rawValue, cursor: 0, limit: nil) }
        let orphaned = try await bob.repo.orphanedChanges()
        #expect(orphaned.first?.lostAccess == true)
        #expect(orphaned.first?.items.count == 1)

        // 6. Nothing the server stores contains a known plaintext marker (needs database access).
        if let uri = ProcessInfo.processInfo.environment["TERMIO_LIVE_MONGO_URI"] {
            let dump = try Self.mongoDump(uri: uri)
            #expect(dump.contains(shared.id.rawValue), "the dump must include the shared vault (positive control)")
            #expect(!dump.contains(marker), "plaintext marker found in the server database")
            #expect(!dump.contains("edited by alice"))
        }

        for device in [alice, alice2, bob] { try await device.session.signOut(force: true) }
    }

    /// Every document of the database at `uri`, binary fields decoded as raw bytes (latin1) so a
    /// plaintext marker inside a stored blob would show up. Needs `mongosh` on the PATH.
    static func mongoDump(uri: String) throws -> String {
        let script = """
        function w(v){ if (v === null || v === undefined) return '';
          if (v instanceof Binary) return v.buffer.toString('latin1');
          if (v instanceof ObjectId || v instanceof Date) return String(v);
          if (Array.isArray(v)) return v.map(w).join('|');
          if (typeof v === 'object') return Object.keys(v).map(k => k + '=' + w(v[k])).join(',');
          return String(v); }
        const out = []; for (const c of db.getCollectionNames()) { db.getCollection(c).find().forEach(d => out.push(c + ':' + w(d))); }
        print(out.join('\\n'));
        """
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = ["mongosh", "--quiet", uri, "--eval", script]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "mongosh dump failed")
        return String(bytes: data, encoding: .isoLatin1) ?? ""
    }
}

/// Per-device network switch for the live harness.
final class OfflineSwitch: @unchecked Sendable {
    let id = UUID().uuidString
    private let lock = NSLock()
    private var offline = false

    init() { OfflineURLProtocol.register(self) }

    var isOffline: Bool {
        get { lock.withLock { offline } }
        set { lock.withLock { offline = newValue } }
    }
}

/// Fails requests of a device whose switch is off, like a lost connection.
final class OfflineURLProtocol: URLProtocol, @unchecked Sendable {
    static let header = "X-Live-Harness-Device"
    nonisolated(unsafe) private static var switches: [String: OfflineSwitch] = [:]
    private static let lock = NSLock()

    static func register(_ device: OfflineSwitch) { lock.withLock { switches[device.id] = device } }

    override static func canInit(with request: URLRequest) -> Bool {
        guard let id = request.value(forHTTPHeaderField: header) else { return false }
        return lock.withLock { switches[id]?.isOffline ?? false }
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
}
