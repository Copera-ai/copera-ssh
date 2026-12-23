import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing
import VaultCrypto

/// "Sign in with Copera" rules of ``AccountSession``: re-sign-in after a dead grant, member
/// switches, device re-binding, minted tokens and the offline launch.
@Suite struct AccountSignInTests {
    /// Copera killed this device's grant (server side, so it also works while the device is
    /// offline): back online, the next call fails `notSignedIn` and the app calls
    /// ``AccountSession/grantRevoked()``.
    static func revokeGrant(of device: TestDevice) async throws {
        let deviceId = try #require(await device.api.deviceId())
        await device.api.server.revokeGrant(deviceId: deviceId)
        device.api.setOffline(false)
        await #expect(throws: APIClientError.notSignedIn) { _ = try await device.session.devices() }
        await device.session.grantRevoked()
        #expect(await device.session.state == .signedOut)
        #expect(await device.session.repository == nil)
        #expect(!device.api.isSignedIn)
    }

    @Test func sameMemberResumesAfterGrantRevokedKeepingDeviceKeysAndCache() async throws {
        let server = FakeServer()
        let (device, _) = try await Harness.account(server, email: "resume@example.com")
        let vault = try await device.vault()
        let deviceId = try #require(await device.api.deviceId())
        let userId = try #require(await device.api.memberId())

        // An edit only the local cache holds (offline outbox), then the grant dies.
        device.api.setOffline(true)
        let host = Host(vaultID: vault.id, address: "cached.example.com", label: "Only in the cache")
        try await device.repo.save(.host(host))
        try await Self.revokeGrant(of: device)
        #expect(try device.keyStore.loadAccountKey() != nil)
        #expect(await device.session.unsyncedChangeCount() == 1)

        try await device.signIn()
        #expect(await device.session.state == .ready)
        // Re-bound to the same device (the hint), no pairing, no recovery, no new device.
        #expect(await device.api.deviceId() == deviceId)
        #expect(await device.api.memberId() == userId)
        #expect(await server.devices.count == 1)
        #expect(device.api.callCount("createPairing") == 0)
        #expect(device.api.callCount("putDeviceKeys") == 0)
        #expect(try await device.snapshot(vault.id).hosts[host.id]?.label == "Only in the cache")

        try await device.sync()
        #expect(await server.items(of: vault.id.rawValue).contains { $0.id == host.id.string })
        #expect(await device.session.unsyncedChangeCount() == 0)
    }

    @Test func differentMemberOnTheSameDeviceWipesKeysAndCache() async throws {
        let server = FakeServer()
        let (device, _) = try await Harness.account(server, email: "first@example.com")
        let firstVault = try await device.vault()
        let firstDevice = try #require(await device.api.deviceId())
        device.api.setOffline(true)
        try await device.repo.save(.host(Host(vaultID: firstVault.id, address: "first.example.com")))
        try await Self.revokeGrant(of: device)

        device.api.ssoEmail = "second@example.com"
        try await device.signIn()
        #expect(await device.session.state == .needsSwitchConfirmation)
        #expect(try device.keyStore.loadAccountKey() != nil)
        try await device.session.continueSwitch()
        #expect(await device.session.state == .needsKeySetup)
        #expect(await device.session.pendingSwitch == nil)
        #expect(await device.session.user?.email == "second@example.com")
        #expect(try device.keyStore.loadAccountKey() == nil)
        #expect(try device.keyStore.loadDeviceKey() == nil)
        #expect(await device.session.unsyncedChangeCount() == 0)
        // The first member's device id is not handed to another member.
        #expect(await device.api.deviceId() != firstDevice)

        let confirmation = try await device.session.beginAccountSetup()
        try await device.session.completeAccountSetup(confirmedGroups: Harness.groups(of: confirmation))
        try await device.sync()
        let vaults = try await device.repo.vaults()
        #expect(vaults.count == 1)
        #expect(!vaults.contains { $0.id == firstVault.id })
    }

    @Test func reSignInPassesThePreviousDeviceAsTheBindHint() async throws {
        let server = FakeServer()
        let (device, _) = try await Harness.account(server, email: "hint@example.com")
        let deviceId = try #require(await device.api.deviceId())
        try await Self.revokeGrant(of: device)
        // The device and its key grant outlive the OAuth grant.
        #expect(await server.devices[deviceId]?.grant != nil)
        #expect(await !server.isSignedIn(deviceId))

        try await device.signIn()
        #expect(device.api.callCount("bindDevice") == 2)
        #expect(await device.session.user?.deviceId == deviceId)
        #expect(await server.isSignedIn(deviceId))
    }

    @Test func otherDevicesSignedOutResumeWithoutPairing() async throws {
        let server = FakeServer()
        let (first, recoveryKey) = try await Harness.account(server, email: "others@example.com")
        let second = try await Harness.secondDevice(server, email: "others@example.com", recoveryKey: recoveryKey)
        let secondId = try #require(await second.api.deviceId())

        try await first.session.api.signOutOtherDevices()
        #expect(await server.devices[secondId]?.grant != nil)
        #expect(try await first.session.devices().first { $0.id == secondId }?.signedIn == false)
        await #expect(throws: APIClientError.notSignedIn) { _ = try await second.session.devices() }
        await second.session.grantRevoked()

        try await second.signIn()
        #expect(await second.session.state == .ready)
        #expect(await second.api.deviceId() == secondId)
        #expect(second.api.callCount("putDeviceKeys") == 1)
    }

    @Test func revokingAnotherDeviceDeletesItAndKillsItsGrant() async throws {
        let server = FakeServer()
        let (first, recoveryKey) = try await Harness.account(server, email: "revoke@example.com")
        let second = try await Harness.secondDevice(server, email: "revoke@example.com", recoveryKey: recoveryKey)
        let secondId = try #require(await second.api.deviceId())

        try await first.session.revokeDevice(id: secondId)
        #expect(await first.session.state == .ready)
        #expect(await server.devices[secondId] == nil)
        await #expect(throws: APIClientError.notSignedIn) { _ = try await second.session.devices() }

        // Signing in again on that Mac gets a new device that needs approval.
        await second.session.grantRevoked()
        try await second.signIn()
        #expect(await second.session.state == .needsDeviceApproval)
        #expect(await second.api.deviceId() != secondId)
    }

    @Test func mintedTokensSignIn() async throws {
        let server = FakeServer()
        _ = try await Harness.account(server, email: "minted@example.com")
        let (tokens, _) = await server.issueGrant(email: "minted@example.com")
        let device = Harness.device(server)
        try await device.session.signIn(accessToken: tokens.accessToken, refreshToken: tokens.refreshToken)
        #expect(await device.session.state == .needsDeviceApproval)
        #expect(await device.session.user?.email == "minted@example.com")
        #expect(device.api.callCount("signIn") == 0)
    }

    @Test func callsBeforeBindingAreRefused() async throws {
        let server = FakeServer()
        let (tokens, _) = await server.issueGrant(email: "unbound@example.com")
        let api = FakeAPI(server: server)
        try api.adoptTokens(accessToken: tokens.accessToken, refreshToken: tokens.refreshToken)
        #expect(try await api.currentSession().deviceId == nil)
        await #expect(throws: APIError(status: 409, code: .unknown, message: "DEVICE_NOT_REGISTERED")) {
            _ = try await api.vaults()
        }
        let device = try await api.bindDevice(APIBindDeviceRequest(name: "Fixture Mac"))
        #expect(try await api.currentSession().deviceId == device.id)
        #expect(try await api.vaults().isEmpty)
    }

    @Test func restoreOfflineWithKeysAndCacheIsReadyWithoutNetwork() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("synckit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var options = Harness.options
        options.cacheDirectory = directory
        let server = FakeServer()
        let (device, _) = try await Harness.account(server, email: "offline@example.com", options: options)
        let vault = try await device.vault()
        let host = Host(vaultID: vault.id, address: "offline.example.com", label: "Offline")
        try await device.repo.save(.host(host))
        try await device.sync()
        try await device.repo.stop()

        let meta = try #require(try SyncCache(directory: directory).accountMeta())
        #expect(meta.workspaceId == FakeServer.workspaceId)
        #expect(meta.workspaceName == FakeServer.workspaceName)
        #expect(meta.email == "offline@example.com")

        device.api.setOffline(true)
        let sessionCalls = device.api.callCount("currentSession")
        let relaunched = AccountSession(api: device.api, keyStore: device.keyStore, options: options)
        try await relaunched.restore()
        #expect(await relaunched.state == .ready)
        #expect(device.api.callCount("currentSession") == sessionCalls)
        let user = try #require(await relaunched.user)
        #expect(user.workspaceName == FakeServer.workspaceName)
        #expect(user.hasKeys)
        let repo = try #require(await relaunched.repository)
        #expect(try await repo.snapshot(of: vault.id).hosts[host.id]?.label == "Offline")
        await repo.stop()
    }
}
