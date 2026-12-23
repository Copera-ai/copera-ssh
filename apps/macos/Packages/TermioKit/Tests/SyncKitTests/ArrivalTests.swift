import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing

/// When the originals of items copied into an account may be deleted: once the server has them all.
@Suite struct ArrivalTests {
    private func account(_ name: String) async throws -> (TestDevice, VaultID, Host) {
        let (device, _) = try await Harness.account(FakeServer(), email: "\(name)@example.com")
        let vault = try await device.vault().id
        return (device, vault, Host(vaultID: vault, address: "\(name).example.com"))
    }

    @Test func itemsHaveArrivedOnceTheServerAcceptedThemAndTheirTags() async throws {
        let (device, vault, host) = try await account("arrival")
        device.api.setOffline(true)
        try await device.repo.save(.host(host))
        try await device.repo.addTag("staging", in: vault)
        #expect(try await device.repo.arrival(of: [host.id], in: vault).waiting.count == 2)
        device.api.setOffline(false)
        try await device.sync()
        #expect(try await device.repo.arrival(of: [host.id], in: vault).isComplete)

        device.api.setOffline(true)
        try await device.edit(host) { $0.label = "Copied again" }
        #expect(try await device.repo.arrival(of: [host.id], in: vault).waiting == [host.id])
    }

    @Test func aRefusedItemHasNotArrivedUntilItIsAccepted() async throws {
        let (device, vault, host) = try await account("arrival-refused")
        await device.api.server.setWriteRefusal(FakeServer.fail(413, .limitExceeded))
        try await device.repo.save(.host(host))
        try await device.sync()
        #expect(try await device.repo.arrival(of: [host.id], in: vault).refused == [host.id])
        await device.api.server.setWriteRefusal(nil)
        try await device.repo.sendOrphanedChanges(of: vault, only: [.random()])
        try await device.sync()
        #expect(try await device.repo.arrival(of: [host.id], in: vault).refused == [host.id])
        try await device.repo.sendOrphanedChanges(of: vault, only: [host.id])
        try await device.sync()
        #expect(try await device.repo.arrival(of: [host.id], in: vault).isComplete)
    }

    @Test func aDiscardedItemIsMissing() async throws {
        let (device, vault, host) = try await account("arrival-discarded")
        await device.api.server.setWriteRefusal(FakeServer.fail(413, .limitExceeded))
        try await device.repo.save(.host(host))
        try await device.sync()
        try await device.repo.discardOrphanedChanges(of: vault, changes: device.repo.shownChanges(of: vault))
        try await device.sync()
        #expect(try await device.repo.arrival(of: [host.id], in: vault).missing == [host.id])
    }

    @Test func anItemDeletedAfterItArrivedStaysDeleted() async throws {
        let (device, vault, host) = try await account("arrival-deleted")
        try await device.repo.save(.host(host))
        try await device.sync()
        try await device.repo.remove([host.id], in: vault)
        try await device.sync()
        #expect(try await device.repo.arrival(of: [host.id], in: vault).isComplete)
    }

    private func add(_ item: VaultItem, over version: String?, on device: TestDevice) async throws -> String {
        try #require(try await device.repo.add(item, over: version))
    }

    @Test func anItemFromOutsideIsSavedOnlyOverTheVersionItKnows() async throws {
        let (device, vault, host) = try await account("guest")
        var edited = host
        edited.label = "Second"
        let first = try await add(.host(host), over: nil, on: device)
        #expect(try await device.repo.add(.host(edited), over: nil) == nil)
        try await device.sync()
        // The server has it as it was saved.
        #expect(try await device.repo.arrival(of: [host.id], in: vault).versions == [host.id: first])
        let second = try await add(.host(edited), over: first, on: device)
        try await device.sync()
        #expect(try await device.snapshot(vault).hosts[host.id]?.label == "Second")

        try await device.edit(host) { $0.label = "In the app" }
        #expect(try await device.repo.add(.host(host), over: second) == nil)
        #expect(try await device.snapshot(vault).hosts[host.id]?.label == "In the app")
        try await device.repo.remove([host.id], in: vault)
        try await device.sync()
        #expect(try await device.repo.arrival(of: [host.id], in: vault).versions.isEmpty)
    }

    /// What tells an edit that never arrived from the version before it, also when this cache is gone.
    @Test func theVersionOfTheServerIsTheOneItAccepted() async throws {
        let server = FakeServer()
        let (device, key) = try await Harness.account(server, email: "guest-version@example.com")
        let vault = try await device.vault().id
        var host = Host(vaultID: vault, address: "version.example.com", label: "One")
        let first = try await add(.host(host), over: nil, on: device)
        try await device.sync()
        await server.setWriteRefusal(FakeServer.fail(413, .limitExceeded))
        host.label = "Two"
        let second = try await add(.host(host), over: first, on: device)
        try await device.sync()
        #expect(first != second)
        #expect(try await device.repo.arrival(of: [host.id], in: vault).versions[host.id] == second)
        let fresh = try await Harness.secondDevice(server, email: "guest-version@example.com", recoveryKey: key)
        #expect(try await fresh.repo.arrival(of: [host.id], in: vault).versions[host.id] == first)
        try await device.repo.discardOrphanedChanges(of: vault, changes: device.repo.shownChanges(of: vault))
        #expect(try await device.repo.arrival(of: [host.id], in: vault).versions[host.id] == first)
    }

    /// Unlike an edit in the app, which is merged: here nobody knows which side is newer.
    @Test func anItemFromOutsideGivesWayToWhatSomeoneElseWrote() async throws {
        let pair = try await RepositoryTests.twoDevices("guest-race@example.com")
        let (first, second, vault) = (pair.first, pair.second, pair.vault.id)
        let new = Host(vaultID: vault, address: "guest.example.com", label: "New")
        var known = Host(vaultID: vault, address: "known.example.com", label: "One")
        let version = try await add(.host(known), over: nil, on: first)
        try await first.sync()
        try await second.sync()

        first.api.setOffline(true)
        _ = try await add(.host(new), over: nil, on: first)
        known.label = "Two"
        _ = try await add(.host(known), over: version, on: first)
        var theirs = new
        theirs.label = "Theirs"
        try await second.repo.save(.host(theirs))
        try await second.edit(known) { $0.username = "ops" }
        try await second.sync()
        first.api.setOffline(false)
        try await first.sync()
        for device in [first, second] {
            try await device.sync()
            let hosts = try await device.snapshot(vault).hosts
            #expect(hosts[new.id]?.label == "Theirs")
            #expect(hosts[known.id]?.label == "One" && hosts[known.id]?.username == "ops")
        }
        #expect(try await first.repo.arrival(of: [new.id, known.id], in: vault).isComplete)
    }

    /// The first save arrived without an answer: the next one still goes on top of it.
    @Test func anItemFromOutsideIsNotOvertakenByItself() async throws {
        let (device, vault, host) = try await account("guest-lost")
        device.api.setEventsMuted(true)
        device.api.setOffline(true)
        let first = try await add(.host(host), over: nil, on: device)
        device.api.loseAnswer("putItem", thenOffline: true)
        device.api.setOffline(false)
        try await device.sync()
        #expect(device.api.isOffline)
        var edited = host
        edited.label = "Second"
        _ = try await add(.host(edited), over: first, on: device)
        device.api.setOffline(false)
        try await device.sync()
        #expect(try await device.snapshot(vault).hosts[host.id]?.label == "Second")
        #expect(try await device.repo.arrival(of: [host.id], in: vault).isComplete)
    }

    /// Whose a vault is comes from the server, not from what this device saw last.
    @Test func aVaultIsOnlyThisUsersUntilSomeoneElseHasAccess() async throws {
        let server = FakeServer()
        let (owner, _) = try await Harness.account(server, email: "standing@example.com")
        let (other, _) = try await Harness.account(server, email: "standing-other@example.com")
        let vault = try await owner.repo.createSharedVault(name: "Team")
        #expect(try await owner.repo.standing(of: vault.id) == VaultStanding(isOwner: true, isShared: false, isUntouched: true))
        try await owner.sync()
        try await owner.repo.save(.host(Host(vaultID: vault.id, address: "standing.example.com")))
        try await owner.sync()
        #expect(try await owner.repo.standing(of: vault.id) == VaultStanding(isOwner: true, isShared: false, isUntouched: false))

        // A team without anybody else in it counts as well.
        let empty = try await owner.repo.createSharedVault(name: "Empty")
        let teamId = await server.createTeam(name: "Ops")
        try await owner.repo.addAccess(.team, id: teamId, role: .viewer, to: empty.id)
        #expect(try await owner.repo.standing(of: empty.id) == VaultStanding(isOwner: true, isShared: true, isUntouched: true))

        let memberId = try #require(await other.api.memberId())
        try await owner.repo.addAccess(.user, id: memberId, role: .manager, to: vault.id)
        #expect(try await owner.repo.standing(of: vault.id).isShared)
        try await other.sync()
        #expect(try await other.repo.standing(of: vault.id) == VaultStanding(isOwner: false, isShared: true, isUntouched: false))

        owner.api.setOffline(true)
        await #expect(throws: (any Error).self) { try await owner.repo.standing(of: empty.id) }
        let personal = try await other.vault().id
        #expect(try await !other.repo.standing(of: personal).isOwner)
    }

    @Test func nothingArrivesInAVaultTheUserDoesNotHave() async throws {
        let (device, _, _) = try await account("arrival-none")
        let other = VaultID.random()
        await #expect(throws: VaultRepositoryError.vaultNotFound(other)) { _ = try await device.repo.arrival(of: [], in: other) }
    }
}
