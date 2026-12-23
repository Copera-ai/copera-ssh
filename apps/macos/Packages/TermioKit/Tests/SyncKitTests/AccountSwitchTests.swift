import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing

/// Someone else signs in on this Mac (`docs/E2E.md` §5.5): what the member before them did not sync is
/// deleted only after a question, and never opened with the other sign-in.
@Suite struct AccountSwitchTests {
    /// The member made a change offline, and then Copera ended their sign-in.
    private func leaveUnsynced(_ device: TestDevice) async throws -> Host {
        let host = try await Host(vaultID: device.vault().id, address: "left.example.com")
        device.api.setOffline(true)
        try await device.repo.save(.host(host))
        try await AccountSignInTests.revokeGrant(of: device)
        return host
    }

    @Test func nobodyIsAskedWhenEverythingWasSynced() async throws {
        let (device, _) = try await Harness.account(FakeServer(), email: "switch-synced@example.com")
        try await AccountSignInTests.revokeGrant(of: device)
        device.api.ssoEmail = "switch-synced-b@example.com"
        try await device.signIn()
        #expect(await device.session.state == .needsKeySetup)
        #expect(try device.keyStore.loadAccountKey() == nil)
    }

    @Test(arguments: [false, true]) func cancellingLeavesTheFirstMemberAsTheyWere(restarts: Bool) async throws {
        let (options, directory) = Harness.onDisk()
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = FakeServer()
        var (device, _) = try await Harness.account(server, email: "alice@example.com", options: options)
        let deviceId = await device.api.deviceId()
        let host = try await leaveUnsynced(device)
        device.api.ssoEmail = "bob@example.com"
        try await device.signIn()
        // The question stays, and the sign-in of one never opens the vaults of the other.
        if restarts { device = try await device.relaunched(options) }
        #expect(await device.session.state == .needsSwitchConfirmation)
        #expect(await device.session.repository == nil)
        #expect(await device.session.pendingSwitch?.message ==
            "You have 1 unsynced change from alice@example.com (\(FakeServer.workspaceName)). It will be deleted if you continue.")
        try await device.session.cancelSwitch()
        #expect(await device.session.state == .signedOut)
        #expect(await device.session.pendingSwitch == nil && !device.api.isSignedIn)

        device.api.ssoEmail = "alice@example.com"
        try await device.signIn()
        #expect(await device.session.state == .ready)
        #expect(await device.api.deviceId() == deviceId)
        try await device.sync()
        #expect(await server.writes().contains { $0.itemId == host.id.string })
        device = try await device.relaunched(options)
        #expect(await device.session.state == .ready)
    }

    @Test func continuingOfflineDeletesNothing() async throws {
        let (device, _) = try await Harness.account(FakeServer(), email: "switch-offline@example.com")
        _ = try await leaveUnsynced(device)
        device.api.ssoEmail = "switch-offline-b@example.com"
        try await device.signIn()
        device.api.setOffline(true)
        await #expect(throws: APIClientError.unreachable("offline")) { try await device.session.continueSwitch() }
        #expect(await device.session.state == .needsSwitchConfirmation)
        #expect(try device.keyStore.loadAccountKey() != nil)
        #expect(await device.session.unsyncedChangeCount() == 1)
    }

    @Test func aSignInThatStoppedBeforeTheMemberWasKnownDoesNotOpenTheCache() async throws {
        let (options, directory) = Harness.onDisk()
        defer { try? FileManager.default.removeItem(at: directory) }
        var (device, _) = try await Harness.account(FakeServer(), email: "switch-stopped@example.com", options: options)
        _ = try await leaveUnsynced(device)
        device.api.ssoEmail = "switch-stopped-b@example.com"
        device.api.dropNext("currentSession")
        await #expect(throws: (any Error).self) { try await device.signIn() }
        device = try await device.relaunched(options)
        #expect(await device.session.state == .needsSwitchConfirmation)
        #expect(await device.session.repository == nil)
        #expect(await device.session.unsyncedChangeCount() == 1)
    }

    @Test func theQuestionSaysWhoseChangesTheyAre() {
        #expect(AccountSwitch(email: "a@example.com", workspaceName: "North", unsyncedChanges: 3).message
            == "You have 3 unsynced changes from a@example.com (North). They will be deleted if you continue.")
        #expect(AccountSwitch(email: nil, workspaceName: nil, unsyncedChanges: 1).message
            == "You have 1 unsynced change from another account. It will be deleted if you continue.")
    }
}
