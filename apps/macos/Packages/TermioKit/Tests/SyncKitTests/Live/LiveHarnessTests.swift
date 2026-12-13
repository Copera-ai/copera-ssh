import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing
import VaultCrypto

/// Two-user end-to-end harness against the real local API (Phase 7 verification). Gated by
/// `TERMIO_LIVE_API=1`; starts nothing itself. See `docs/sync.md` § Live harness for the commands
/// (Mongo from `deploy/compose.dev.yml`, `pnpm -F @termio/api dev` with `REGISTRATION_MODE=open`).
/// Optional: `TERMIO_LIVE_API_URL` (default `http://127.0.0.1:3000/api`), `TERMIO_LIVE_MONGO_DB`
/// (default `termio-dev`).
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TERMIO_LIVE_API"] == "1"))
struct LiveHarnessTests {
    nonisolated static let baseURL = URL(string: ProcessInfo.processInfo.environment["TERMIO_LIVE_API_URL"] ?? "http://127.0.0.1:3000/api")
    nonisolated static let password = "live-fixture-password-1"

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
                configuration: APIConfiguration(baseURL: LiveHarnessTests.baseURL), tokenStore: InMemoryTokenStore(),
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

    static func account(email: String, name: String) async throws -> LiveDevice {
        let device = LiveDevice.make(name: "\(name) Mac")
        try await device.session.register(email: email, password: password, name: name)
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
        let emailA = "live-a-\(run)@termio.test"
        let emailB = "live-b-\(run)@termio.test"

        // 1. Two accounts; a second device for A, approved by pairing (SAS on both sides).
        let alice = try await Self.account(email: emailA, name: "Alice")
        let bob = try await Self.account(email: emailB, name: "Bob")
        let alice2 = LiveDevice.make(name: "Alice Laptop")
        try await alice2.session.signIn(email: emailA, password: Self.password)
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

        // 2. Shared vault + invitation with the commit-then-reveal code.
        let shared = try await alice.repo.createSharedVault(name: "Live \(run)")
        let invitation = try await alice.repo.invite(email: emailB, role: .editor, to: shared.id)
        let bobInvitation = try #require(try await bob.repo.invitations().incoming.first { $0.id == invitation.id })
        let ownerFlow = try await alice.repo.ownerInvitationFlow(for: invitation)
        let inviteeFlow = try await bob.repo.inviteeInvitationFlow(for: bobInvitation)
        ownerFlow.pollInterval = .milliseconds(200)
        inviteeFlow.pollInterval = .milliseconds(200)
        ownerFlow.start()
        await inviteeFlow.accept()
        try await Self.waitUntil("security codes") {
            if case .showCode = ownerFlow.state, case .showCode = inviteeFlow.state { return true }
            return false
        }
        guard case let .showCode(ownerCode) = ownerFlow.state, case let .showCode(inviteeCode) = inviteeFlow.state else { return }
        #expect(ownerCode == inviteeCode)
        await ownerFlow.confirmCodesMatch()
        await inviteeFlow.confirmCodesMatch()
        try await Self.waitUntil("membership") { ownerFlow.state == .completed && inviteeFlow.state == .completed }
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
        let bobId = try #require(bob.api.storedTokens()?.userId)
        try await alice.repo.removeMember(bobId, from: shared.id)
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

        // 6. Nothing the server stores contains a known plaintext marker.
        let dump = try Self.mongoDump()
        #expect(dump.contains(emailA), "the dump must include the test account (positive control)")
        #expect(!dump.contains(marker), "plaintext marker found in the server database")
        #expect(!dump.contains("edited by alice"))

        for device in [alice, alice2, bob] { try await device.session.signOut(force: true) }
    }

    /// Every document of the API database, binary fields decoded as raw bytes (latin1) so a
    /// plaintext marker inside a stored blob would show up.
    static func mongoDump() throws -> String {
        let database = ProcessInfo.processInfo.environment["TERMIO_LIVE_MONGO_DB"] ?? "termio-dev"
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
        let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../../../..").standardized
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = [
            "docker", "compose", "-f", root.appending(path: "deploy/compose.dev.yml").path, "exec", "-T", "mongo",
            "mongosh", "--quiet", database, "--eval", script,
        ]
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
