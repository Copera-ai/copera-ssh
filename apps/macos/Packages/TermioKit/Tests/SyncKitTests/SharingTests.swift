import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing
import VaultCrypto

/// Shared vaults with direct people (`docs/api-sharing.md`, `docs/E2E-vaults.md` §6, §9): access,
/// automatic grants, roles, removal with rotation, leaving and waiting for access.
@MainActor
@Suite struct SharingTests {
    @Test func addedPersonIsGrantedAndReadsAndWrites() async throws {
        let setup = try await SharedSetup.make("rw")
        let host = try await setup.save("team.example.com", on: setup.owner)
        let (member, memberId) = try await setup.add("rw-member@example.com")

        #expect(await setup.member(memberId)?.state == .active)
        #expect(await setup.member(memberId)?.grant?.granterId == setup.ownerId)
        #expect(try await setup.phase(member) == .synced)
        #expect(try await member.snapshot(setup.vault.id).hosts[host.id]?.address == "team.example.com")
        #expect(try await member.repo.role(in: setup.vault.id) == .editor)
        #expect(try await member.repo.memberState(in: setup.vault.id) == .active)

        var edited = try #require(try await member.snapshot(setup.vault.id).hosts[host.id])
        edited.username = "member-edit"
        try await member.repo.save(.host(edited))
        try await member.sync()
        try await setup.owner.sync()
        #expect(try await setup.owner.snapshot(setup.vault.id).hosts[host.id]?.username == "member-edit")

        let access = try await setup.owner.repo.access(of: setup.vault.id)
        #expect(access.map(\.principalId) == [memberId])
        #expect(access.first?.memberCount == nil)
        let members = try await setup.owner.repo.members(of: setup.vault.id)
        #expect(members.map(\.userId) == [setup.ownerId, memberId])
        #expect(members.first?.keyStatus == .me)
        #expect(members.first?.sources.isEmpty == true)
        #expect(members.last?.sources.map(\.principalType) == [.user])
    }

    @Test func viewerCannotWrite() async throws {
        let setup = try await SharedSetup.make("viewer")
        let (member, _) = try await setup.add("viewer-member@example.com", role: .viewer)
        #expect(try await member.repo.status(of: setup.vault.id)?.readOnly == true)
        await #expect(throws: VaultRepositoryError.readOnly(setup.vault.id)) {
            try await member.repo.save(.host(Host(vaultID: setup.vault.id, address: "nope.example.com")))
        }
    }

    @Test func writesQueuedBeforeADowngradeAreRefused() async throws {
        let setup = try await SharedSetup.make("downgrade")
        let host = try await setup.save("downgrade.example.com", on: setup.owner)
        let (member, memberId) = try await setup.add("downgrade-member@example.com")

        member.api.setOffline(true)
        var edited = try #require(try await member.snapshot(setup.vault.id).hosts[host.id])
        edited.label = "Queued by member"
        try await member.repo.save(.host(edited))
        try await setup.owner.repo.changeAccess(.user, id: memberId, role: .viewer, in: setup.vault.id)
        #expect(await setup.member(memberId)?.role == .viewer)
        member.api.setOffline(false)
        try await member.sync()

        let orphaned = try await member.repo.orphanedChanges()
        #expect(orphaned.count == 1)
        #expect(orphaned.first?.lostAccess == false)
        try await setup.owner.sync()
        #expect(try await setup.owner.snapshot(setup.vault.id).hosts[host.id]?.label == nil)
    }

    @Test func removingAccessRotatesAndCutsAccess() async throws {
        let setup = try await SharedSetup.make("remove")
        let host = try await setup.save("rotate.example.com", on: setup.owner)
        let (member, memberId) = try await setup.add("remove-member@example.com")
        let revBefore = await setup.server.items(of: setup.vaultId).first { $0.id == host.id.string }?.rev ?? 0

        member.api.setOffline(true)
        var edited = try #require(try await member.snapshot(setup.vault.id).hosts[host.id])
        edited.label = "Edited after removal"
        try await member.repo.save(.host(edited))

        try await setup.owner.repo.removeAccess(.user, id: memberId, from: setup.vault.id)
        let state = try #require(await setup.server.vaultState(setup.vaultId))
        #expect(state.keyVersion == 2)
        #expect(!state.rotationPending)
        #expect(state.members.map(\.userId) == [setup.ownerId])
        #expect(state.items.values.filter { !$0.deleted }.allSatisfy { $0.keyVersion == 2 })
        #expect(state.items[host.id.string]?.rev == revBefore + 1)
        #expect(await setup.server.storedPin(vaultId: setup.vaultId, pinner: setup.ownerId, subject: memberId) == nil)

        let secret = try await setup.save("after.example.com", on: setup.owner)
        member.api.setOffline(false)
        try await member.sync()
        #expect(try await !member.repo.vaults().contains { $0.id == setup.vault.id })
        let orphaned = try await member.repo.orphanedChanges()
        #expect(orphaned.first?.lostAccess == true)
        await #expect(throws: APIError.self) { _ = try await member.api.changes(vaultId: setup.vaultId, cursor: 0, limit: nil) }

        // Even with the blob, the old key does not open what was written after the removal.
        let oldKey = try #require(try await member.repo.runtimes[setup.vault.id]?.keys[1])
        let envelope = try #require(await setup.server.items(of: setup.vaultId).first { $0.id == secret.id.string })
        let blob = try #require(envelope.blob.flatMap { Data(base64URL: $0) })
        let cipher = try ItemCipher(vaultId: Codec.vaultObjectId(setup.vault.id), vaultKey: oldKey)
        #expect(throws: (any Error).self) { _ = try ItemCodec.open(blob, itemId: secret.id, keyVersion: envelope.keyVersion, cipher: cipher) }
        try await member.repo.discardOrphanedChanges(of: setup.vault.id, changes: member.repo.shownChanges(of: setup.vault.id))
        #expect(try await member.repo.orphanedChanges().isEmpty)
    }

    @Test func leavingTriggersTheOwnersRotation() async throws {
        let setup = try await SharedSetup.make("leave")
        _ = try await setup.save("leave.example.com", on: setup.owner)
        let (member, _) = try await setup.add("leave-member@example.com")
        setup.owner.api.setOffline(true)
        try await member.repo.leave(setup.vault.id)
        #expect(await setup.server.vaultState(setup.vaultId)?.rotationPending == true)
        setup.owner.api.setOffline(false)
        #expect(try await !member.repo.vaults().contains { $0.id == setup.vault.id })

        try await setup.owner.sync()
        let state = try #require(await setup.server.vaultState(setup.vaultId))
        #expect(!state.rotationPending)
        #expect(state.keyVersion == 2)
        #expect(state.members.count == 1)
        #expect(state.access.isEmpty)
        #expect(try await setup.owner.repo.status(of: setup.vault.id)?.readOnly == false)
    }

    @Test func leaveRules() async throws {
        let setup = try await SharedSetup.make("rules")
        await #expect(throws: FakeServer.fail(409, .ownerCannotLeave)) { try await setup.owner.repo.leave(setup.vault.id) }

        let (member, memberId) = try await SharedSetup.person(setup.server, "rules-member@example.com")
        let teamId = await setup.server.createTeam(name: "Ops", participants: [memberId])
        try await setup.owner.repo.addAccess(.team, id: teamId, role: .viewer, to: setup.vault.id)
        try await member.sync()
        await #expect(throws: FakeServer.fail(409, .teamMember, teamIds: [teamId])) { try await member.repo.leave(setup.vault.id) }

    }

    @Test func pendingMemberWaitsForAccessUntilAGranterSyncs() async throws {
        let setup = try await SharedSetup.make("waiting")
        let host = try await setup.save("waiting.example.com", on: setup.owner)
        let (member, memberId) = try await SharedSetup.person(setup.server, "waiting-member@example.com")
        setup.owner.api.setOffline(true)
        try await setup.addWithoutGranting(memberId, role: .editor)
        try await member.sync()
        #expect(try await setup.phase(member) == .waitingForAccess)
        #expect(try await member.repo.memberState(in: setup.vault.id) == .pending)
        let status = try #require(try await member.repo.status(of: setup.vault.id))
        #expect(status.readOnly)
        #expect(try await member.snapshot(setup.vault.id).hosts.isEmpty)
        #expect(try await member.repo.members(of: setup.vault.id).map(\.userId) == [memberId])

        setup.owner.api.setOffline(false)
        try await setup.owner.sync()
        try await member.sync()
        #expect(try await setup.phase(member) == .synced)
        #expect(try await member.snapshot(setup.vault.id).hosts[host.id] != nil)
    }

    @Test func pendingMemberMayLeave() async throws {
        let setup = try await SharedSetup.make("decline")
        let (member, memberId) = try await SharedSetup.person(setup.server, "decline-member@example.com")
        setup.owner.api.setOffline(true)
        try await setup.addWithoutGranting(memberId, role: .viewer)
        try await member.sync()
        #expect(try await setup.phase(member) == .waitingForAccess)
        try await member.repo.leave(setup.vault.id)
        let state = try #require(await setup.server.vaultState(setup.vaultId))
        #expect(state.members.count == 1)
        #expect(!state.rotationPending)
    }

    @Test func managersAreTheOwnersCall() async throws {
        let setup = try await SharedSetup.make("mgr")
        let (manager, _) = try await setup.add("mgr-manager@example.com", role: .manager)
        let (_, otherId) = try await SharedSetup.person(setup.server, "mgr-other@example.com")
        await #expect(throws: FakeServer.fail(403, .ownerOnly)) {
            try await manager.repo.addAccess(.user, id: otherId, role: .manager, to: setup.vault.id)
        }
        let (editor, _) = try await setup.add("mgr-editor@example.com")
        await #expect(throws: SyncError.notManager(setup.vault.id)) {
            try await editor.repo.addAccess(.user, id: otherId, role: .viewer, to: setup.vault.id)
        }
        await #expect(throws: SyncError.notManager(setup.vault.id)) { try await manager.repo.deleteVault(setup.vault.id) }
        try await manager.repo.renameVault(setup.vault.id, to: "Renamed")
        #expect(await setup.server.vaultState(setup.vaultId)?.name == "Renamed")
    }

    @Test func itemsUnderANewerKeyWaitForTheGrant() async throws {
        let setup = try await SharedSetup.make("newer")
        let first = try await setup.save("v1.example.com", on: setup.owner)
        let (member, memberId) = try await setup.add("newer-member@example.com")
        let cursorBefore = try #require(try await member.repo.runtimes[setup.vault.id]?.cursor)

        await setup.server.withholdGrant(vaultId: setup.vaultId, userId: memberId)
        try await setup.owner.repo.rotateKeys(of: setup.vault.id)
        let second = try await setup.save("v2.example.com", on: setup.owner)
        let changeSeq = try #require(await setup.server.vaultState(setup.vaultId)?.changeSeq)

        try await member.sync()
        let waiting = try #require(try await member.repo.status(of: setup.vault.id))
        #expect(waiting.phase == .waitingForKey)
        #expect(waiting.readOnly && waiting.showsStaleItems)
        #expect(try await member.repo.runtimes[setup.vault.id]?.cursor == cursorBefore)
        let stale = try await member.snapshot(setup.vault.id)
        #expect(stale.hosts[first.id] != nil && stale.hosts[second.id] == nil)
        var edit = try #require(stale.hosts[first.id])
        edit.label = "edited while waiting"
        await #expect(throws: SyncError.waitingForKey(setup.vault.id)) { try await member.repo.save(.host(edit)) }

        await setup.server.releaseGrant(vaultId: setup.vaultId, userId: memberId)
        try await member.sync()
        #expect(try await member.repo.runtimes[setup.vault.id]?.cursor == changeSeq)
        #expect(try await member.snapshot(setup.vault.id).hosts[second.id] != nil)
        #expect(try await setup.phase(member) == .synced)
        try await member.repo.save(.host(edit))
        try await member.sync()
        try await setup.owner.sync()
        #expect(try await setup.owner.snapshot(setup.vault.id).hosts[first.id]?.label == "edited while waiting")
    }
}
