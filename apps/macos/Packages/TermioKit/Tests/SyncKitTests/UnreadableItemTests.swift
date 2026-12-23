import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing
@testable import VaultCrypto

/// Items that do not open (`docs/E2E-vaults.md` §8.4, §9.2): kept, shown, and never in the way.
@Suite struct UnreadableItemTests {
    private func overwrite(_ host: Host, in setup: SharedSetup, by device: TestDevice) async throws {
        let current = try #require(await setup.server.items(of: setup.vaultId).first { $0.id == host.id.string })
        _ = try await device.api.putItem(
            vaultId: setup.vaultId, itemId: host.id.string,
            APIPutItemRequest(baseRev: current.rev, keyVersion: current.keyVersion, blob: FakeServer.unopenableBlob())
        )
    }

    @Test func aRotationCarriesAnItemThatDoesNotOpen() async throws {
        let setup = try await SharedSetup.make("junk-rotate")
        let host = try await setup.save("junk-rotate.example.com", on: setup.owner)
        let (member, memberId) = try await setup.add("junk-rotate-m@example.com")
        let junkId = ItemID.random().string
        _ = try await member.api.putItem(
            vaultId: setup.vaultId, itemId: junkId, APIPutItemRequest(baseRev: 0, keyVersion: 1, blob: FakeServer.unopenableBlob())
        )
        try await setup.owner.repo.removeAccess(.user, id: memberId, from: setup.vault.id)
        let state = await setup.server.vaultState(setup.vaultId)
        #expect(state?.keyVersion == 2 && state?.rotationPending == false)
        #expect(state?.items[junkId]?.keyVersion == 2)
        #expect(try await setup.owner.snapshot(setup.vault.id).hosts[host.id] != nil)
        #expect(try await setup.phase(setup.owner) == .synced)

        // And the next one too, with the junk under a key version it was never sealed for.
        try await setup.owner.repo.rotateKeys(of: setup.vault.id)
        #expect(await setup.server.vaultState(setup.vaultId)?.keyVersion == 3)
    }

    @Test func aRotationSealsAPlaintextThisAppCannotReadAsItIs() async throws {
        let setup = try await SharedSetup.make("junk-sealed")
        let host = try await setup.save("junk-sealed.example.com", on: setup.owner)
        let (member, _) = try await setup.add("junk-sealed-m@example.com")
        let plaintext = Data(repeating: 0xFF, count: 64) // No valid length, and no padding.
        func cipher() async throws -> ItemCipher {
            let key = try #require(try await setup.owner.repo.runtimes[setup.vault.id]?.currentKey)
            return try ItemCipher(vaultId: Codec.vaultObjectId(setup.vault.id), vaultKey: key)
        }
        let blob = try await cipher().sealBytes(plaintext, itemId: Codec.itemId(host.id)).blob
        _ = try await setup.owner.api.putItem(
            vaultId: setup.vaultId, itemId: host.id.string, APIPutItemRequest(baseRev: 1, keyVersion: 1, blob: blob.base64URLString)
        )

        // The member decides to replace it, offline.
        try await member.sync()
        member.api.setOffline(true)
        try await member.edit(host) { $0.label = "Mine" }
        let change = try #require(try await member.repo.orphanedChanges().first?.changes.first)
        try await member.repo.sendOrphanedChanges(of: setup.vault.id, replacing: [change.id])

        try await setup.owner.repo.rotateKeys(of: setup.vault.id)
        let stored = try #require(await setup.server.vaultState(setup.vaultId)?.items[host.id.string])
        #expect(stored.keyVersion == 2)
        let sealed = try SealedItem(id: Codec.itemId(host.id), keyVersion: 2, blob: Codec.bytes(stored.blob, "blob"))
        #expect((try? await cipher().openBytes(sealed).data) == plaintext)
        #expect(try await setup.owner.snapshot(setup.vault.id).hosts[host.id]?.address == host.address)
        #expect(try await setup.owner.repo.status(of: setup.vault.id)?.unreadableItems == 1)

        // Still the version that was decided about: no second question.
        member.api.setOffline(false)
        try await member.sync()
        #expect(try await member.repo.status(of: setup.vault.id)?.isFullySynced == true)
        try await setup.owner.sync()
        #expect(try await setup.owner.snapshot(setup.vault.id).hosts[host.id]?.label == "Mine")
    }

    @Test func aRefusedChangeAsksBeforeItReplacesAVersionThatCannotBeRead() async throws {
        let setup = try await SharedSetup.make("junk-refused")
        let host = try await setup.save("junk-refused.example.com", on: setup.owner)
        let (member, _) = try await setup.add("junk-refused-m@example.com")
        await setup.server.setWriteRefusal(FakeServer.fail(413, .limitExceeded))
        try await setup.owner.edit(host) { $0.label = "Mine" }
        try await setup.owner.sync()
        await setup.server.setWriteRefusal(nil)
        try await overwrite(host, in: setup, by: member)
        try await setup.owner.sync()
        let repo = try await setup.owner.repo
        let change = try #require(await repo.orphanedChanges().first?.changes.first)
        #expect(change.hasChangedSince)
        let before = await setup.server.items(of: setup.vaultId)
        try await repo.sendOrphanedChanges(of: setup.vault.id)
        try await setup.owner.sync()
        #expect(await setup.server.items(of: setup.vaultId) == before)

        // Refused again after the choice: it asks again.
        await setup.server.setWriteRefusal(FakeServer.fail(413, .limitExceeded))
        try await repo.sendOrphanedChanges(of: setup.vault.id, replacing: [change.id])
        try await setup.owner.sync()
        #expect(await repo.orphanedChanges().first?.changes.first?.hasChangedSince == true)
        await setup.server.setWriteRefusal(nil)
        try await repo.sendOrphanedChanges(of: setup.vault.id, replacing: [change.id])
        try await setup.owner.sync()
        try await member.sync()
        #expect(try await member.snapshot(setup.vault.id).hosts[host.id]?.label == "Mine")
    }

    @Test func aChosenRestoreGoesOutAfterARotationCarriedTheItem() async throws {
        let setup = try await SharedSetup.make("junk-carried")
        let host = try await setup.save("junk-carried.example.com", on: setup.owner)
        let (member, _) = try await setup.add("junk-carried-m@example.com")
        try await overwrite(host, in: setup, by: setup.owner)
        try await member.sync()
        member.api.setOffline(true)
        try await member.repo.restoreUnreadableItems([host.id], in: setup.vault.id)
        try await setup.owner.sync()
        try await setup.owner.repo.rotateKeys(of: setup.vault.id)
        member.api.setOffline(false)
        try await member.sync()
        #expect(try await member.repo.orphanedChanges().isEmpty)
        try await setup.owner.sync()
        #expect(try await setup.owner.repo.status(of: setup.vault.id)?.unreadableItems == 0)
        #expect(try await setup.owner.snapshot(setup.vault.id).hosts[host.id]?.address == host.address)
    }

    @Test func theLastReadableVersionStaysAndCanBeRestored() async throws {
        let setup = try await SharedSetup.make("junk-restore")
        let host = try await setup.save("junk-restore.example.com", on: setup.owner)
        let (member, _) = try await setup.add("junk-restore-m@example.com")
        try await overwrite(host, in: setup, by: member)
        try await setup.owner.sync()
        let repo = try await setup.owner.repo
        #expect(await repo.status(of: setup.vault.id)?.unreadableItems == 1)
        let unreadable = try #require(try await repo.unreadableItems(of: setup.vault.id).first)
        #expect(unreadable.id == host.id)
        guard case let .host(shown)? = unreadable.lastReadable else { return #expect(Bool(false), "no last readable version") }
        #expect(shown.address == host.address)
        #expect(try await repo.snapshot(of: setup.vault.id).hosts[host.id]?.address == host.address)

        try await repo.restoreUnreadableItems([host.id], in: setup.vault.id)
        try await setup.owner.sync()
        try await member.sync()
        #expect(await repo.status(of: setup.vault.id)?.unreadableItems == 0)
        #expect(await repo.status(of: setup.vault.id)?.isFullySynced == true)
        #expect(try await member.snapshot(setup.vault.id).hosts[host.id]?.address == host.address)
    }

    @Test func anUnreadableItemCanBeDeletedForEveryone() async throws {
        let setup = try await SharedSetup.make("junk-delete")
        let (member, _) = try await setup.add("junk-delete-m@example.com")
        let junk = ItemID.random()
        _ = try await member.api.putItem(
            vaultId: setup.vaultId, itemId: junk.string, APIPutItemRequest(baseRev: 0, keyVersion: 1, blob: FakeServer.unopenableBlob())
        )
        try await setup.owner.sync()
        let repo = try await setup.owner.repo
        let listed = try await repo.unreadableItems(of: setup.vault.id)
        #expect(listed == [UnreadableItem(id: junk, lastReadable: nil)])
        try await repo.restoreUnreadableItems([junk], in: setup.vault.id) // Nothing to restore: it stays.
        #expect(try await repo.unreadableItems(of: setup.vault.id) == listed)
        try await repo.deleteUnreadableItems([junk], in: setup.vault.id)
        try await setup.owner.sync()
        try await member.sync()
        #expect(await setup.server.vaultState(setup.vaultId)?.items[junk.string]?.deleted == true)
        #expect(try await member.repo.unreadableItems(of: setup.vault.id).isEmpty)
    }

    @Test func anEditWaitsBeforeItReplacesAVersionThatCannotBeRead() async throws {
        let setup = try await SharedSetup.make("junk-edit")
        var host = try await setup.save("junk-edit.example.com", on: setup.owner)
        let (member, _) = try await setup.add("junk-edit-m@example.com")
        setup.owner.api.setOffline(true)
        host.label = "Mine"
        try await setup.owner.repo.save(.host(host))
        try await overwrite(host, in: setup, by: member)
        setup.owner.api.setOffline(false)
        try await setup.owner.sync()
        let repo = try await setup.owner.repo
        let orphans = try #require(await repo.orphanedChanges().first)
        let change = try #require(orphans.changes.first)
        #expect(change.reason == .unreadable && change.hasChangedSince)
        #expect(orphans.canSend && !orphans.lostAccess)
        #expect(await repo.status(of: setup.vault.id)?.refusedChanges == 1)

        try await repo.sendOrphanedChanges(of: setup.vault.id) // Not without the person's choice.
        #expect(await repo.orphanedChanges().first?.changes.count == 1)
        try await repo.sendOrphanedChanges(of: setup.vault.id, replacing: [change.id])
        try await setup.owner.sync()
        try await member.sync()
        #expect(await repo.orphanedChanges().isEmpty)
        #expect(try await member.snapshot(setup.vault.id).hosts[host.id]?.label == "Mine")
    }
}
