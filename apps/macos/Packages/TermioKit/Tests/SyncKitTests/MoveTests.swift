import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing

/// A move deletes the source only once the server has it at the destination (`docs/E2E.md` §10).
@Suite struct MoveTests {
    /// One user with two devices and two vaults. The first device moves while it is offline.
    private struct Story {
        let server: FakeServer
        var device: TestDevice
        let other: TestDevice
        let source: Vault
        let destination: Vault

        static func make(_ email: String, options: AccountSession.Options = Harness.options) async throws -> Story {
            let server = FakeServer()
            let (device, recoveryKey) = try await Harness.account(server, email: email, options: options)
            let other = try await Harness.secondDevice(server, email: email, recoveryKey: recoveryKey)
            let destination = try await device.repo.createSharedVault(name: "Destination")
            device.api.setEventsMuted(true)
            return try await Story(server: server, device: device, other: other, source: device.vault(), destination: destination)
        }

        func save(_ label: String, in parent: ItemID? = nil) async throws -> Host {
            let host = Host(vaultID: source.id, address: "move.example.com", label: label, parentID: parent)
            try await device.repo.save(.host(host))
            try await device.sync()
            try await other.sync()
            return host
        }

        func move(_ id: ItemID) async throws -> [ItemID: ItemID] {
            device.api.setOffline(true)
            return try await device.repo.transfer(TransferRequest(ids: [id], from: source.id, to: destination.id, mode: .move))
        }

        func refuse(_ vault: Vault, after accepted: Int = 0) async {
            await server.setWriteRefusal(FakeServer.fail(413, .limitExceeded), in: vault.id.rawValue, after: accepted)
        }

        func goOnline() async throws {
            device.api.setOffline(false)
            try await device.sync()
            try await other.sync()
        }

        func isDeleted(_ id: ItemID) async -> Bool? { await server.vaultState(source.id.rawValue)?.items[id.string]?.deleted }

        func live(in vault: Vault) async -> Int { await server.items(of: vault.id.rawValue).filter { !$0.deleted }.count }

        func host(_ host: Host, on device: TestDevice) async throws -> Host? { try await device.snapshot(host.vaultID).hosts[host.id] }
    }

    @Test(arguments: [false, true]) func aMoveTheDestinationRefusesLeavesTheSource(restarts: Bool) async throws {
        let (options, directory) = Harness.onDisk()
        defer { try? FileManager.default.removeItem(at: directory) }
        var story = try await Story.make("move-refused@example.com", options: options)
        let host = try await story.save("Original")
        let ids = try await story.move(host.id)
        #expect(try await story.host(host, on: story.device) == nil) // Shown as moved until the server answers.
        if restarts { story.device = try await story.device.relaunched(options) }
        await story.refuse(story.destination)
        let notifications = try await story.device.repo.notifications()
        try await story.goOnline()
        let stopped = SyncNotification.moveStopped(source: story.source.id, destination: story.destination.id)
        #expect(await notifications.first { $0 == stopped } != nil)

        #expect(await story.isDeleted(host.id) == false)
        #expect(try await story.host(host, on: story.device)?.label == "Original")
        #expect(try await story.host(host, on: story.other)?.label == "Original")
        let refused = try #require(try await story.device.repo.orphanedChanges().first)
        #expect(refused.vault.id == story.destination.id && refused.changes.map(\.reason) == [.limitExceeded])

        // The move is over: sending the copy again deletes nothing.
        await story.server.setWriteRefusal(nil)
        try await story.device.repo.sendOrphanedChanges(of: story.destination.id)
        try await story.device.sync()
        try await story.device.sync()
        #expect(await story.isDeleted(host.id) == false)
        let copy = try #require(ids[host.id])
        #expect(try await story.device.snapshot(story.destination.id).hosts[copy]?.label == "Original")
        #expect(await story.live(in: story.destination) == 1)
    }

    @Test func theSourceStaysWhileTheDestinationHasNotAnsweredYes() async throws {
        let story = try await Story.make("move-waits@example.com")
        let host = try await story.save("Original")
        _ = try await story.move(host.id)
        await story.server.setWriteRefusal(FakeServer.fail(403, .forbidden), in: story.destination.id.rawValue) // This may change.
        try await story.goOnline()
        #expect(await story.isDeleted(host.id) == false)
        #expect(try await story.device.repo.status(of: story.source.id)?.pendingChanges == 1)

        await story.server.setWriteRefusal(nil)
        try await story.device.sync()
        #expect(await story.isDeleted(host.id) == true)
        #expect(await story.live(in: story.destination) == 1)
        #expect(try await story.device.repo.status(of: story.source.id)?.isFullySynced == true)
    }

    @Test func oneRefusedItemKeepsTheWholeMoveAtTheSource() async throws {
        let story = try await Story.make("move-group@example.com")
        let group = HostGroup(vaultID: story.source.id, name: "Group")
        try await story.device.repo.save(.group(group))
        let hosts = [try await story.save("One", in: group.id), try await story.save("Two", in: group.id)]
        _ = try await story.move(group.id)
        await story.refuse(story.destination, after: 1)
        try await story.goOnline()
        #expect(await story.live(in: story.destination) == 1)
        for id in [group.id] + hosts.map(\.id) { #expect(await story.isDeleted(id) == false) }
        let snapshot = try await story.device.snapshot(story.source.id)
        #expect(snapshot.groups[group.id] != nil)
        #expect(snapshot.hosts.values.filter { $0.parentID == group.id }.count == 2)
    }

    @Test func anUnsentEditComesBackOnTheNewestVersion() async throws {
        let story = try await Story.make("move-edit-back@example.com")
        let host = try await story.save("Original")
        story.device.api.setOffline(true)
        try await story.device.edit(host) { $0.label = "Mine" }
        _ = try await story.move(host.id)
        try await story.other.edit(host) { $0.port = 2200 }
        try await story.other.sync()
        await story.refuse(story.destination)
        try await story.goOnline()
        try await story.device.sync()
        try await story.other.sync()
        let current = try await story.host(host, on: story.other)
        #expect(current?.label == "Mine" && current?.port == 2200)
    }

    @Test func anItemTheServerNeverHadComesBack() async throws {
        let story = try await Story.make("move-new-back@example.com")
        story.device.api.setOffline(true)
        let host = Host(vaultID: story.source.id, address: "never-sent.example.com")
        try await story.device.repo.save(.host(host))
        _ = try await story.move(host.id)
        await story.refuse(story.destination)
        try await story.goOnline()
        try await story.device.sync()
        try await story.other.sync()
        #expect(try await story.host(host, on: story.device) != nil)
        #expect(try await story.host(host, on: story.other) != nil)
    }

    @Test func anEditWaitingSinceBeforeTheMoveDoesNotSendTheDeleteFirst() async throws {
        let story = try await Story.make("move-order@example.com")
        let host = try await story.save("Original")
        story.device.api.setOffline(true)
        try await story.device.edit(host) { $0.label = "Mine" } // The delete takes its place in the queue.
        let ids = try await story.move(host.id)
        try await story.goOnline()
        let writes = await story.server.writes().suffix(2)
        #expect(writes.map(\.vaultId) == [story.destination.id.rawValue, story.source.id.rawValue])
        #expect(writes.map(\.deleted) == [false, true])
        let copy = try #require(ids[host.id])
        #expect(try await story.device.snapshot(story.destination.id).hosts[copy]?.label == "Mine")
        #expect(try await story.device.repo.status(of: story.source.id)?.pendingChanges == 0)
    }

    @Test func aMoveWhoseAnswerWasLostGoesOn() async throws {
        let story = try await Story.make("move-lost@example.com")
        let host = try await story.save("Original")
        _ = try await story.move(host.id)
        story.device.api.loseAnswer("putItem")
        try await story.goOnline()
        try await story.device.sync()
        #expect(await story.isDeleted(host.id) == true)
        #expect(try await story.device.repo.status(of: story.source.id)?.isFullySynced == true)
    }

    @Test(arguments: [false, true]) func anItemMovedTwiceEndsInTheLastVaultThatTakesIt(isRefused: Bool) async throws {
        let story = try await Story.make("move-twice@example.com")
        let last = try await story.device.repo.createSharedVault(name: "Last")
        let host = try await story.save("Original")
        let inMiddle = try #require(try await story.move(host.id)[host.id])
        let second = try await story.device.repo.transfer(
            TransferRequest(ids: [inMiddle], from: story.destination.id, to: last.id, mode: .move)
        )
        if isRefused { await story.refuse(last) }
        try await story.goOnline()
        try await story.device.sync()
        #expect(await story.isDeleted(host.id) == true)
        #expect(try await story.device.snapshot(story.destination.id).hosts.keys.contains(inMiddle) == isRefused)
        #expect(await story.live(in: story.destination) == (isRefused ? 1 : 0))
        #expect(await story.live(in: last) == (isRefused ? 0 : 1))
        let inLast = try #require(second[inMiddle])
        #expect(try await story.device.snapshot(last.id).hosts[inLast] != nil)
    }

    @Test func aMovedItemDeletedBeforeItWasSentIsDeletedAtTheSource() async throws {
        let story = try await Story.make("move-delete@example.com")
        let host = try await story.save("Original")
        let copy = try #require(try await story.move(host.id)[host.id])
        try await story.device.repo.remove([copy], in: story.destination.id)
        try await story.goOnline()
        #expect(await story.isDeleted(host.id) == true)
        #expect(try await story.device.repo.status(of: story.source.id)?.isFullySynced == true)
    }

    @Test func losingTheDestinationBeforeTheMoveWasSentLeavesTheSource() async throws {
        let story = try await Story.make("move-lost-vault@example.com")
        let host = try await story.save("Original")
        _ = try await story.move(host.id)
        _ = await story.server.hide(story.destination.id.rawValue)
        try await story.goOnline()
        try await story.device.sync()
        #expect(await story.isDeleted(host.id) == false)
        #expect(try await story.host(host, on: story.device) != nil)
        #expect(try await story.device.repo.orphanedChanges().map(\.lostAccess) == [true])
    }

    @Test func discardingARefusedCopyDeletesNothingAtTheSource() async throws {
        let story = try await Story.make("move-discard@example.com")
        let host = try await story.save("Original")
        _ = try await story.move(host.id)
        await story.refuse(story.destination)
        try await story.goOnline()
        try await story.device.repo.discardOrphanedChanges(of: story.destination.id, changes: story.device.repo.shownChanges(of: story.destination.id))
        try await story.device.sync()
        #expect(await story.isDeleted(host.id) == false)
        #expect(try await story.host(host, on: story.device) != nil)
    }
}
