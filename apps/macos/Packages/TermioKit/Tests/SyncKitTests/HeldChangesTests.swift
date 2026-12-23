import APIKit
import Foundation
import GRDB
@testable import SyncKit
import TermioCore
import Testing
import VaultCrypto

/// Changes that are not sent by themselves (`docs/E2E-vaults.md` §9.3): refused ones, and those from
/// before this user lost the vault. Nothing drops them without a choice.
@Suite struct HeldChangesTests {
    /// A member who edited `host` offline, was removed, and synced since.
    private struct Removed {
        let setup: SharedSetup
        let member: TestDevice
        let memberId: String
        let host: Host
    }

    private func removedMember(_ prefix: String, _ edit: (SyncedVaultRepository, Host) async throws -> Void) async throws -> Removed {
        let setup = try await SharedSetup.make(prefix)
        let host = try await setup.save("\(prefix).example.com", on: setup.owner)
        let (member, memberId) = try await setup.add("\(prefix)-m@example.com")
        member.api.setOffline(true)
        try await edit(member.repo, host)
        try await setup.owner.repo.removeAccess(.user, id: memberId, from: setup.vault.id)
        member.api.setOffline(false)
        try await member.sync()
        return Removed(setup: setup, member: member, memberId: memberId, host: host)
    }

    private func relabel(_ label: String) -> (SyncedVaultRepository, Host) async throws -> Void {
        { repo, host in
            var edited = host
            edited.label = label
            try await repo.save(.host(edited))
        }
    }

    private func addBack(_ removed: Removed) async throws {
        try await removed.setup.owner.repo.addAccess(.user, id: removed.memberId, role: .editor, to: removed.setup.vault.id)
        try await removed.member.sync()
    }

    @Test func changesSurviveBeingRemovedAndAddedBack() async throws {
        let removed = try await removedMember("kept-back", relabel("Offline work"))
        let (repo, vault) = (try await removed.member.repo, removed.setup.vault.id)
        let lost = try #require(await repo.orphanedChanges().first)
        #expect(lost.lostAccess && !lost.canSend && lost.changes.first?.reason == .lostAccess)
        #expect(await removed.member.session.unsyncedChangeCount() == 1)

        try await addBack(removed)
        let kept = try #require(await repo.orphanedChanges().first)
        #expect(!kept.lostAccess && kept.canSend)
        #expect(kept.changes.map(\.reason) == [.earlierAccess])
        #expect(kept.changes.first?.hasChangedSince == false)
        #expect(await repo.status(of: vault)?.isFullySynced == false)
        #expect(try await repo.snapshot(of: vault).hosts[removed.host.id]?.label != "Offline work") // Not applied by itself.

        try await repo.sendOrphanedChanges(of: vault)
        try await removed.member.sync()
        try await removed.setup.owner.sync()
        #expect(await repo.orphanedChanges().isEmpty)
        #expect(await repo.status(of: vault)?.isFullySynced == true)
        #expect(try await removed.setup.owner.snapshot(vault).hosts[removed.host.id]?.label == "Offline work")
    }

    @Test func aChangeOnAnItemWithANewerVersionNeedsAChoice() async throws {
        let removed = try await removedMember("kept-newer", relabel("Mine"))
        let (repo, vault) = (try await removed.member.repo, removed.setup.vault.id)
        var theirs = removed.host
        theirs.label = "Theirs"
        try await removed.setup.owner.repo.save(.host(theirs))
        try await removed.setup.owner.sync()
        try await addBack(removed)
        let change = try #require(await repo.orphanedChanges().first?.changes.first)
        #expect(change.hasChangedSince)
        try await repo.sendOrphanedChanges(of: vault)
        try await removed.member.sync()
        #expect(await repo.orphanedChanges().first?.changes.map(\.id) == [change.id])
        #expect(try await repo.snapshot(of: vault).hosts[removed.host.id]?.label == "Theirs")

        try await repo.sendOrphanedChanges(of: vault, replacing: [change.id])
        try await removed.member.sync()
        try await removed.setup.owner.sync()
        #expect(try await removed.setup.owner.snapshot(vault).hosts[removed.host.id]?.label == "Mine")
    }

    @Test func aKeptDeleteIsShownWithItsItem() async throws {
        let removed = try await removedMember("kept-delete") { repo, host in try await repo.remove([host.id], in: host.vaultID) }
        let repo = try await removed.member.repo
        try await addBack(removed)
        let change = try #require(await repo.orphanedChanges().first?.changes.first)
        #expect(change.isDelete && change.item?.id == removed.host.id)
        #expect(await repo.orphanedChanges().first?.items.isEmpty == true)
        try await repo.sendOrphanedChanges(of: removed.setup.vault.id)
        try await removed.member.sync()
        try await removed.setup.owner.sync()
        #expect(try await removed.setup.owner.snapshot(removed.setup.vault.id).hosts.isEmpty)
    }

    @Test func someChangesCanBeCopiedAndTheRestDiscarded() async throws {
        let removed = try await removedMember("kept-copy") { repo, host in
            var edited = host
            edited.label = "Edited"
            try await repo.save(.host(edited))
            try await repo.save(.host(Host(vaultID: host.vaultID, address: "new.example.com")))
        }
        let (repo, vault) = (try await removed.member.repo, removed.setup.vault.id)
        let personal = try await removed.member.vault()
        let changes = try #require(await repo.orphanedChanges().first?.changes)
        #expect(changes.count == 2)
        let added = try #require(changes.first { change in
            if case let .host(host)? = change.item { host.address == "new.example.com" } else { false }
        })
        try await repo.copyOrphanedChanges(of: vault, to: personal.id, changes: [added.id])
        let copies = try await repo.snapshot(of: personal.id).hosts
        #expect(copies.values.map(\.address) == ["new.example.com"])
        #expect(copies[added.item?.id ?? .random()] == nil) // A new id.
        #expect(await repo.orphanedChanges().first?.changes.count == 1)
        try await repo.discardOrphanedChanges(of: vault, changes: repo.shownChanges(of: vault))
        #expect(await repo.orphanedChanges().isEmpty)
        #expect(await repo.status(of: vault) == nil) // The vault went with its last change.
    }

    @Test func deletingAVaultKeepsTheChangesThatWereNotSent() async throws {
        let setup = try await SharedSetup.make("kept-vault")
        await setup.server.setWriteRefusal(FakeServer.fail(413, .limitExceeded))
        try await setup.owner.repo.save(.host(Host(vaultID: setup.vault.id, address: "kept-vault.example.com")))
        try await setup.owner.sync()
        try await setup.owner.repo.deleteVault(setup.vault.id)
        let orphans = try #require(try await setup.owner.repo.orphanedChanges().first)
        #expect(orphans.lostAccess && orphans.items.count == 1)
    }

    @Test func refusedChangesAreShownRebasedAndSentAgain() async throws {
        let tests = ConflictTests()
        let setup = try await ConflictTests.setUp("refused@example.com")
        let vault = setup.vault.id
        await setup.server.setWriteRefusal(FakeServer.fail(413, .limitExceeded))
        try await tests.edit(setup.first, setup) { $0.label = "Mine" }
        try await setup.first.sync()
        let repo = try await setup.first.repo
        #expect(await repo.orphanedChanges().first?.changes.map(\.reason) == [.limitExceeded])
        let refused = try #require(await repo.status(of: vault))
        #expect(refused.phase == .synced && refused.refusedChanges == 1 && !refused.isFullySynced)

        await setup.server.setWriteRefusal(nil)
        try await tests.edit(setup.second, setup) { $0.port = 2200 }
        try await setup.second.sync()
        try await setup.first.sync()
        #expect(await repo.status(of: vault)?.refusedChanges == 1) // Not sent by itself.
        try await repo.sendOrphanedChanges(of: vault)
        try await setup.first.sync()
        try await setup.second.sync()
        let host = try #require(try await setup.second.snapshot(vault).hosts[setup.host.id])
        #expect(host.label == "Mine" && host.port == 2200)
        #expect(await repo.status(of: vault)?.isFullySynced == true)
    }

    @Test func aRefusedChangeThatIsEditedAgainGoesOut() async throws {
        let tests = ConflictTests()
        let setup = try await ConflictTests.setUp("refused-edit@example.com")
        await setup.server.setWriteRefusal(FakeServer.fail(400, .validationError))
        try await tests.edit(setup.first, setup) { $0.label = "Mine" }
        try await setup.first.sync()
        #expect(try await setup.first.repo.orphanedChanges().first?.changes.map(\.reason) == [.invalid])
        await setup.server.setWriteRefusal(nil)
        try await tests.edit(setup.second, setup) { $0.port = 2200 }
        try await setup.second.sync()
        try await setup.first.sync()
        try await tests.edit(setup.first, setup) { $0.label = "Mine again" }
        try await setup.first.sync()
        try await setup.second.sync()
        let host = try #require(try await setup.second.snapshot(setup.vault.id).hosts[setup.host.id])
        #expect(host.label == "Mine again" && host.port == 2200)
    }

    @Test func aPendingMemberSeesItsChangesAndTheyGoOutWithTheAccess() async throws {
        let setup = try await SharedSetup.make("kept-pending")
        let host = try await setup.save("kept-pending.example.com", on: setup.owner)
        let (member, memberId) = try await setup.add("kept-pending-m@example.com")
        let ownKey = try #require(await setup.server.users[memberId]?.bundle?.identityPublicKey)
        member.api.setOffline(true)
        try await relabel("Mine")(member.repo, host)
        // Another key on the server parks the member at the next rotation.
        await setup.server.replaceIdentityKey(of: memberId, with: SharedSetup.strangerKey())
        try await setup.owner.repo.rotateKeys(of: setup.vault.id)
        member.api.setOffline(false)
        try await member.sync()
        let orphans = try #require(try await member.repo.orphanedChanges().first)
        #expect(orphans.lostAccess && !orphans.canSend && orphans.changes.map(\.reason) == [.lostAccess])
        let waiting = try #require(try await member.repo.status(of: setup.vault.id))
        #expect(waiting.phase == .waitingForAccess && waiting.refusedChanges == 1)

        await setup.server.replaceIdentityKey(of: memberId, with: ownKey)
        try await setup.owner.sync()
        try await member.sync()
        try await setup.owner.sync()
        #expect(try await member.repo.orphanedChanges().isEmpty)
        #expect(try await setup.owner.snapshot(setup.vault.id).hosts[host.id]?.label == "Mine")
    }

    @Test func aWriteRefusedAsPendingMemberIsKeptAndTheOtherVaultsGoOn() async throws {
        let setup = try await SharedSetup.make("push-pending")
        let personal = try await setup.owner.vault()
        let (_, newcomer) = try await SharedSetup.person(setup.server, "push-pending-m@example.com")
        await setup.server.setWriteRefusal(FakeServer.fail(403, .pendingMember))
        setup.owner.api.setOffline(true)
        let host = Host(vaultID: personal.id, address: "push-pending.example.com")
        try await setup.owner.repo.save(.host(host))
        try await setup.addWithoutGranting(newcomer, role: .viewer)
        setup.owner.api.setOffline(false)
        try await setup.owner.sync()
        #expect(await setup.member(newcomer)?.state == .active)
        let status = try #require(try await setup.owner.repo.status(of: personal.id))
        #expect(status.phase == .synced && status.pendingChanges == 1)
        await setup.server.setWriteRefusal(nil)
        try await setup.owner.sync()
        #expect(try await setup.owner.repo.status(of: personal.id)?.isFullySynced == true)
    }

    @Test func anItemThatIsTooLargeIsNotSaved() async throws {
        let (device, _) = try await Harness.account(FakeServer(), email: "too-large@example.com")
        let vault = try await device.vault()
        let host = Host(vaultID: vault.id, address: "too-large.example.com", comment: String(repeating: "x", count: 70_000))
        await #expect(throws: SyncError.itemTooLarge) { try await device.repo.save(.host(host)) }
        #expect(try await device.snapshot(vault.id).hosts.isEmpty)
        #expect(try await device.repo.status(of: vault.id)?.pendingChanges == 0)
    }

    enum NextStep: CaseIterable { case tryAgain, edit, replace, theirsShrinks }

    @Test(arguments: NextStep.allCases)
    func aChangeThatDoesNotFitWithANewerVersionNeverUndoesIt(next: NextStep) async throws {
        let (options, directory) = Harness.onDisk()
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = FakeServer()
        var (first, recoveryKey) = try await Harness.account(server, email: "too-large-behind@example.com", options: options)
        let second = try await Harness.secondDevice(server, email: "too-large-behind@example.com", recoveryKey: recoveryKey)
        let (mine, theirs) = (String(repeating: "m", count: 40_000), String(repeating: "t", count: 40_000))
        let vault = try await first.vault().id
        let host = Host(vaultID: vault, address: "too-large-behind.example.com", port: 22)
        try await first.repo.save(.host(host))
        try await first.sync()
        try await second.sync()
        first.api.setOffline(true)
        try await first.edit(host) { $0.comment = mine }
        try await second.edit(host) { ($0.startupCommand, $0.port) = (theirs, 2200) }
        try await second.sync()
        first.api.setOffline(false)
        try await first.sync()
        first = try await first.relaunched(options)
        try await first.sync()
        let change = try #require(try await first.repo.orphanedChanges().first?.changes.first)
        #expect(change.reason == .tooLarge && change.hasChangedSince)

        switch next {
        case .tryAgain: try await first.repo.sendOrphanedChanges(of: vault)
        case .replace: try await first.repo.sendOrphanedChanges(of: vault, replacing: [change.id])
        case .edit:
            try await first.edit(host) { $0.comment = "Short" }
            let merged = try await first.snapshot(vault).hosts[host.id]
            #expect(merged?.comment == "Short" && merged?.port == 2200)
        case .theirsShrinks:
            try await second.edit(host) { $0.startupCommand = "ls" }
            try await second.sync()
        }
        try await first.sync()
        try await second.sync()
        let current = try #require(try await second.snapshot(vault).hosts[host.id])
        let expected: (comment: String?, command: String?, port: Int) = switch next {
        case .tryAgain: (nil, theirs, 2200)
        case .edit: ("Short", theirs, 2200)
        case .replace: (mine, nil, 22)
        case .theirsShrinks: (mine, "ls", 2200)
        }
        #expect((current.comment ?? "") == (expected.comment ?? ""))
        #expect((current.startupCommand ?? "") == (expected.command ?? ""))
        #expect(current.port == expected.port)
        #expect(try await first.repo.status(of: vault)?.pendingChanges == (next == .tryAgain ? 1 : 0))
    }

    @Test func aChangeThatIsBehindIsMergedBeforeItIsSent() async throws {
        let tests = ConflictTests()
        let setup = try await ConflictTests.setUp("behind@example.com")
        let (vault, id) = (setup.vault.id.rawValue, setup.host.id.string)
        setup.first.api.setOffline(true)
        try await tests.edit(setup.first, setup) { $0.label = "Mine" }
        try await tests.edit(setup.second, setup) { $0.port = 2200 }
        try await setup.second.sync()
        let newer = try #require(await setup.server.items(of: vault).first { $0.id == id })
        // The newer version was pulled when a key was missing, so the change is not on top of it.
        try await setup.first.repo.cache.write { db in
            var item = try #require(try db.item(vaultId: vault, itemId: id))
            var entry = try #require(try db.outboxEntry(vaultId: vault, itemId: id))
            entry.putBehind(item.readable)
            entry.baseRev = newer.rev
            (item.rev, item.seq, item.blob) = (newer.rev, newer.seq, newer.blob.flatMap { Data(base64URL: $0) })
            try item.update(db)
            try entry.update(db)
        }
        setup.first.api.setOffline(false)
        try await setup.first.sync()
        try await setup.second.sync()
        let host = try #require(try await setup.second.snapshot(setup.vault.id).hosts[setup.host.id])
        #expect(host.label == "Mine" && host.port == 2200)
        #expect(try await setup.first.repo.status(of: setup.vault.id)?.isFullySynced == true)
    }

    @Test func aKeptDeleteOfAnItemThatDoesNotOpenIsSent() async throws {
        let removed = try await removedMember("kept-junk") { repo, host in try await repo.remove([host.id], in: host.vaultID) }
        let (setup, id) = (removed.setup, removed.host.id.string)
        let current = try #require(await setup.server.items(of: setup.vaultId).first { $0.id == id })
        _ = try await setup.owner.api.putItem(
            vaultId: setup.vaultId, itemId: id,
            APIPutItemRequest(baseRev: current.rev, keyVersion: current.keyVersion, blob: FakeServer.unopenableBlob())
        )
        try await addBack(removed)
        let repo = try await removed.member.repo
        let change = try #require(await repo.orphanedChanges().first?.changes.first)
        try await repo.sendOrphanedChanges(of: setup.vault.id, replacing: [change.id])
        try await removed.member.sync()
        #expect(await setup.server.vaultState(setup.vaultId)?.items[id]?.deleted == true)
    }

    @Test func aChangeIsMergedAndSentWhenTheRemovalWasNeverSeen() async throws {
        let setup = try await SharedSetup.make("never-seen")
        let host = try await setup.save("never-seen.example.com", on: setup.owner)
        let (member, memberId) = try await setup.add("never-seen-m@example.com")
        member.api.setOffline(true)
        try await relabel("Offline work")(member.repo, host)
        try await setup.owner.repo.removeAccess(.user, id: memberId, from: setup.vault.id)
        try await setup.owner.edit(host) { $0.port = 2200 }
        try await setup.owner.sync()
        try await setup.owner.repo.addAccess(.user, id: memberId, role: .editor, to: setup.vault.id)
        member.api.setOffline(false)
        try await member.sync()
        try await setup.owner.sync()
        #expect(try await member.repo.orphanedChanges().isEmpty)
        let current = try await setup.owner.snapshot(setup.vault.id).hosts[host.id]
        #expect(current?.label == "Offline work" && current?.port == 2200)
    }

    @Test(arguments: [false, true]) func aChangeNobodySawStays(isCopied: Bool) async throws {
        let removed = try await removedMember("kept-seen") { repo, host in
            try await repo.save(.host(Host(vaultID: host.vaultID, address: "seen.example.com")))
            try await repo.save(.host(Host(vaultID: host.vaultID, address: "unseen.example.com")))
        }
        let (repo, vault) = (try await removed.member.repo, removed.setup.vault.id)
        let changes = try #require(await repo.orphanedChanges().first?.changes)
        // The list was read when only the first one was there.
        if isCopied {
            try await repo.copyOrphanedChanges(of: vault, to: removed.member.vault().id, changes: [changes[0].id])
        } else {
            try await repo.discardOrphanedChanges(of: vault, changes: [changes[0].id])
        }
        #expect(await repo.orphanedChanges().first?.changes.map(\.id) == [changes[1].id])
    }

    @Test func onlyOneChangeOfAnItemGoesAtATime() async throws {
        let removed = try await removedMember("kept-twice", relabel("First"))
        let (repo, vault) = (try await removed.member.repo, removed.setup.vault.id)
        try await addBack(removed)
        removed.member.api.setOffline(true)
        try await removed.member.edit(removed.host) { $0.port = 2200 }
        try await removed.setup.owner.repo.removeAccess(.user, id: removed.memberId, from: vault)
        removed.member.api.setOffline(false)
        try await removed.member.sync()
        try await addBack(removed)
        let changes = try #require(await repo.orphanedChanges().first?.changes)
        #expect(changes.map(\.hasChangedSince) == [false, false])

        // Also when both are chosen: nobody has seen one next to the other.
        try await repo.sendOrphanedChanges(of: vault, replacing: Set(changes.map(\.id)))
        try await removed.member.sync()
        try await removed.setup.owner.sync()
        let sent = try await removed.setup.owner.snapshot(vault).hosts[removed.host.id]
        #expect(sent?.label == "First" && sent?.port == removed.host.port)
        let left = try #require(await repo.orphanedChanges().first?.changes)
        #expect(left.map(\.id) == [changes[1].id] && left.first?.hasChangedSince == true)

        try await repo.sendOrphanedChanges(of: vault, replacing: [changes[1].id])
        try await removed.member.sync()
        try await removed.setup.owner.sync()
        #expect(try await removed.setup.owner.snapshot(vault).hosts[removed.host.id]?.port == 2200)
        #expect(await repo.orphanedChanges().isEmpty)
    }

    @Test func aKeptChangeOfADeletedItemAsksAlsoWithoutTheVersionItWasMadeFrom() async throws {
        let removed = try await removedMember("kept-gone", relabel("Mine"))
        let (repo, vault) = (try await removed.member.repo, removed.setup.vault.id)
        // As an earlier version of the app kept it.
        try await repo.cache.write { try $0.execute(sql: "UPDATE kept SET baseKeyVersion = NULL, baseBlob = NULL") }
        try await removed.setup.owner.repo.remove([removed.host.id], in: vault)
        try await removed.setup.owner.sync()
        try await addBack(removed)
        let change = try #require(await repo.orphanedChanges().first?.changes.first)
        #expect(change.hasChangedSince)
        try await repo.sendOrphanedChanges(of: vault)
        try await removed.member.sync()
        try await removed.setup.owner.sync()
        #expect(try await removed.setup.owner.snapshot(vault).hosts.isEmpty)
        try await repo.sendOrphanedChanges(of: vault, replacing: [change.id])
        try await removed.member.sync()
        try await removed.setup.owner.sync()
        #expect(try await removed.setup.owner.snapshot(vault).hosts[removed.host.id]?.label == "Mine")
    }

    @Test func aChangeWhoseKeyIsNotHereWaitsAndTheOthersGo() async throws {
        let (device, _) = try await Harness.account(FakeServer(), email: "no-key@example.com")
        let vault = try await device.vault().id
        let stuck = Host(vaultID: vault, address: "no-key.example.com")
        device.api.setOffline(true)
        try await device.repo.save(.host(stuck))
        try await device.repo.cache.write {
            try $0.execute(sql: "UPDATE outbox SET keyVersion = 9 WHERE itemId = ?", arguments: [stuck.id.string])
        }
        let other = Host(vaultID: vault, address: "with-key.example.com")
        try await device.repo.save(.host(other))
        device.api.setOffline(false)
        try await device.sync()
        #expect(await device.api.server.items(of: vault.rawValue).map(\.id) == [other.id.string])
        let status = try #require(try await device.repo.status(of: vault))
        #expect(status.phase == .synced && status.pendingChanges == 1)
    }

    @Test func twoEditsThatOnlyFitApartAreHeld() async throws {
        let tests = ConflictTests()
        let setup = try await ConflictTests.setUp("too-large-merge@example.com")
        setup.first.api.setOffline(true)
        try await tests.edit(setup.first, setup) { $0.comment = String(repeating: "a", count: 40_000) }
        try await tests.edit(setup.second, setup) { $0.startupCommand = String(repeating: "b", count: 40_000) }
        try await setup.second.sync()
        setup.first.api.setOffline(false)
        try await setup.first.sync()
        let repo = try await setup.first.repo
        #expect(await repo.orphanedChanges().first?.changes.map(\.reason) == [.tooLarge])
        #expect(await repo.status(of: setup.vault.id)?.phase == .synced)
    }
}
