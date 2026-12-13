import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing
import VaultCrypto

@Suite struct AccountTests {
    @Test func registerSetupAndPersonalVault() async throws {
        let server = FakeServer()
        let device = Harness.device(server)
        try await device.session.register(email: "alice@example.com", password: Harness.password, name: "Alice")
        #expect(await device.session.state == .needsKeySetup)

        let confirmation = try await device.session.beginAccountSetup()
        #expect(confirmation.recoveryKey.split(separator: "-").count == 13)
        #expect(!confirmation.groupsToConfirm.isEmpty)
        var wrong = Harness.groups(of: confirmation)
        if let first = confirmation.groupsToConfirm.first { wrong[first] = "!!!!" }
        await #expect(throws: SyncError.recoveryConfirmationMismatch) {
            try await device.session.completeAccountSetup(confirmedGroups: wrong)
        }
        #expect(await device.session.state == .needsKeySetup)
        #expect(await server.users.values.first?.bundle == nil)

        let typed = Harness.groups(of: confirmation).mapValues { $0.lowercased() + " " }
        try await device.session.completeAccountSetup(confirmedGroups: typed)
        #expect(await device.session.state == .ready)
        try await device.sync()
        let vaults = try await device.repo.vaults()
        #expect(vaults.count == 1)
        #expect(vaults.first?.kind == .personal)
        #expect(await server.vaults.count == 1)
        #expect(try await device.api.me().hasKeys)
    }

    @Test func restoreOnAFreshSessionUnlocksWithoutSetup() async throws {
        let server = FakeServer()
        let (device, _) = try await Harness.account(server, email: "restore@example.com")
        let vault = try await device.vault()
        let host = Host(vaultID: vault.id, address: "restore.example.com", label: "Restore")
        try await device.repo.save(.host(host))
        try await device.sync()
        try await device.repo.stop()

        let relaunched = AccountSession(api: device.api, keyStore: device.keyStore, options: Harness.options)
        try await relaunched.restore()
        #expect(await relaunched.state == .ready)
        let repo = try #require(await relaunched.repository)
        await repo.syncNow()
        #expect(try await repo.snapshot(of: vault.id).hosts[host.id]?.label == "Restore")
    }

    @Test func restoreWithoutTokensIsSignedOut() async throws {
        let device = Harness.device(FakeServer())
        try await device.session.restore()
        #expect(await device.session.state == .signedOut)
    }

    @Test func signOutRefusesUnsyncedChangesUnlessForced() async throws {
        let server = FakeServer()
        let (device, _) = try await Harness.account(server, email: "signout@example.com")
        let vault = try await device.vault()
        device.api.setOffline(true)
        try await device.repo.save(.host(Host(vaultID: vault.id, address: "offline.example.com")))
        #expect(await device.session.unsyncedChangeCount() == 1)
        await #expect(throws: SyncError.unsyncedChanges(1)) { try await device.session.signOut() }
        #expect(await device.session.state == .ready)

        try await device.session.signOut(force: true)
        #expect(await device.session.state == .signedOut)
        #expect(await device.session.repository == nil)
        #expect(try device.keyStore.loadAccountKey() == nil)
        #expect(try device.keyStore.loadDeviceKey() == nil)
        #expect(await device.session.unsyncedChangeCount() == 0)
        #expect(!device.api.isSignedIn)
    }

    @Test func signOutOnlineDeletesTheServerDevice() async throws {
        let server = FakeServer()
        let (device, _) = try await Harness.account(server, email: "logout@example.com")
        let deviceId = try #require(device.api.storedTokens()?.deviceId)
        try await device.session.signOut()
        #expect(await server.devices[deviceId] == nil)
    }

    @Test func recoveryKeyOnASecondDevice() async throws {
        let server = FakeServer()
        let (first, recoveryKey) = try await Harness.account(server, email: "recover@example.com")
        let vault = try await first.vault()
        let host = Host(vaultID: vault.id, address: "shared.example.com", label: "Both devices")
        try await first.repo.save(.host(host))
        try await first.sync()

        let second = Harness.device(server)
        try await second.session.signIn(email: "recover@example.com", password: Harness.password)
        #expect(await second.session.state == .needsDeviceApproval)

        var typo = Array(recoveryKey)
        let last = typo.count - 1
        typo[last] = typo[last] == "A" ? "B" : "A"
        await #expect(throws: SyncError.recoveryKeyTypo) { try await second.session.recover(recoveryKey: String(typo)) }
        await #expect(throws: SyncError.wrongRecoveryKey) {
            try await second.session.recover(recoveryKey: RecoveryKey.generate().encoded)
        }
        #expect(await second.session.state == .needsDeviceApproval)

        try await second.session.recover(recoveryKey: recoveryKey.lowercased())
        #expect(await second.session.state == .ready)
        try await second.sync()
        #expect(try await second.snapshot(vault.id).hosts[host.id]?.label == "Both devices")
        let deviceId = try #require(second.api.storedTokens()?.deviceId)
        #expect(await server.devices[deviceId]?.grant != nil)
    }

    @Test func wrongPasswordIsRejected() async throws {
        let server = FakeServer()
        _ = try await Harness.account(server, email: "pw@example.com")
        let device = Harness.device(server)
        await #expect(throws: APIError.self) { try await device.session.signIn(email: "pw@example.com", password: "nope-nope-nope") }
        #expect(await device.session.state == .signedOut)
    }

    @MainActor
    @Test func pairingApprovesTheNewDevice() async throws {
        let server = FakeServer()
        let (approver, _) = try await Harness.account(server, email: "pair@example.com")
        let vault = try await approver.vault()
        let host = Host(vaultID: vault.id, address: "paired.example.com")
        try await approver.repo.save(.host(host))
        try await approver.sync()

        let newcomer = Harness.device(server)
        try await newcomer.session.signIn(email: "pair@example.com", password: Harness.password)
        #expect(await newcomer.session.state == .needsDeviceApproval)
        let requestFlow = newcomer.session.makePairingRequest()
        requestFlow.start()
        try await Harness.waitUntil("waiting for approver") { requestFlow.state == .waitingForApprover }

        let incoming = try await approver.session.openPairingRequests()
        #expect(incoming.count == 1)
        let approval = approver.session.makePairingApproval(for: try #require(incoming.first))
        approval.start()
        try await Harness.waitUntil("both codes") {
            if case .showCode = requestFlow.state, case .confirm = approval.state { return true }
            return false
        }
        guard case let .showCode(requesterCode) = requestFlow.state, case let .confirm(approverCode, _) = approval.state else {
            Issue.record("unexpected states")
            return
        }
        #expect(requesterCode == approverCode)
        #expect(requesterCode.filter(\.isNumber).count == 6)

        await approval.approve()
        #expect(approval.state == .approved)
        try await Harness.waitUntil("requester approved") { requestFlow.state == .approved }
        #expect(await newcomer.session.state == .ready)
        try await newcomer.sync()
        #expect(try await newcomer.snapshot(vault.id).hosts[host.id]?.address == "paired.example.com")
    }

    @MainActor
    @Test func pairingDeniedFailsTheRequester() async throws {
        let server = FakeServer()
        let (approver, _) = try await Harness.account(server, email: "deny@example.com")
        let newcomer = Harness.device(server)
        try await newcomer.session.signIn(email: "deny@example.com", password: Harness.password)
        let requestFlow = newcomer.session.makePairingRequest()
        requestFlow.start()
        try await Harness.waitUntil("request open") { try await !approver.session.openPairingRequests().isEmpty }
        let approval = approver.session.makePairingApproval(for: try #require(try await approver.session.openPairingRequests().first))
        approval.start()
        try await Harness.waitUntil("approver confirm") {
            if case .confirm = approval.state { return true }
            return false
        }
        await approval.deny()
        try await Harness.waitUntil("requester failed") { requestFlow.state == .failed(.pairingDenied) }
        #expect(await newcomer.session.state == .needsDeviceApproval)
    }
}
