import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing
import VaultCrypto

/// Teams, managers, TOFU pins, changed keys, owner transfer and succession (plan §6.7;
/// `docs/E2E-vaults.md` §6.5, §6.6, §7.5, §7.6, §9).
@MainActor
@Suite struct TeamSharingTests {
    @Test func teamJoinIsPendingUntilTheOwnersAppGrants() async throws {
        let setup = try await SharedSetup.make("team")
        let host = try await setup.save("team.example.com", on: setup.owner)
        let teamId = await setup.server.createTeam(name: "Ops")
        try await setup.owner.repo.addAccess(.team, id: teamId, role: .editor, to: setup.vault.id)
        #expect(try await setup.owner.repo.access(of: setup.vault.id).first?.memberCount == 0)

        let (member, memberId) = try await SharedSetup.person(setup.server, "team-member@example.com")
        setup.owner.api.setOffline(true)
        await setup.server.addParticipant(memberId, to: teamId)
        try await member.sync()
        #expect(await setup.member(memberId)?.state == .pending)
        #expect(try await setup.phase(member) == .waitingForAccess)

        setup.owner.api.setOffline(false)
        try await setup.owner.sync()
        #expect(await setup.member(memberId)?.state == .active)
        try await member.sync()
        #expect(try await setup.phase(member) == .synced)
        #expect(try await member.snapshot(setup.vault.id).hosts[host.id] != nil)

        // TOFU both ways (§7.6): the owner pinned the member to grant, the member pinned the owner
        // to open the grant. Both show "Unverified".
        #expect(await setup.pinKind(by: setup.ownerId, about: memberId) == .tofu)
        #expect(await setup.pinKind(by: memberId, about: setup.ownerId) == .tofu)
        #expect(try await setup.keyStatus(of: memberId, seenBy: setup.owner) == .unverified)
        #expect(try await setup.keyStatus(of: setup.ownerId, seenBy: member) == .unverified)
        let row = try #require(try await setup.owner.repo.members(of: setup.vault.id).first { $0.userId == memberId })
        #expect(row.sources.map(\.principalId) == [teamId])
        #expect(row.state == .active && row.role == .editor)
    }

    @Test func granterHearsGrantNeededAndGrantsWithoutAClick() async throws {
        let setup = try await SharedSetup.make("sse")
        let teamId = await setup.server.createTeam(name: "Live")
        try await setup.owner.repo.addAccess(.team, id: teamId, role: .viewer, to: setup.vault.id)
        let (_, memberId) = try await SharedSetup.person(setup.server, "sse-member@example.com")
        await setup.server.addParticipant(memberId, to: teamId)
        try await Harness.waitUntil("granted from SSE") { await setup.member(memberId)?.state == .active }
    }

    @Test func leavingTheTeamRemovesTheMemberAndTheOwnerRotates() async throws {
        let setup = try await SharedSetup.make("teamleave")
        _ = try await setup.save("teamleave.example.com", on: setup.owner)
        let (member, memberId) = try await SharedSetup.person(setup.server, "teamleave-member@example.com")
        let teamId = await setup.server.createTeam(name: "Ops", participants: [memberId])
        try await setup.owner.repo.addAccess(.team, id: teamId, role: .editor, to: setup.vault.id)
        try await member.sync()
        #expect(try await setup.phase(member) == .synced)

        setup.owner.api.setOffline(true)
        await setup.server.removeParticipant(memberId, from: teamId)
        #expect(await setup.member(memberId) == nil)
        #expect(await setup.server.vaultState(setup.vaultId)?.rotationPending == true)
        setup.owner.api.setOffline(false)
        try await setup.owner.sync()
        let state = try #require(await setup.server.vaultState(setup.vaultId))
        #expect(state.keyVersion == 2 && !state.rotationPending)
        try await member.sync()
        #expect(try await !member.repo.vaults().contains { $0.id == setup.vault.id })
    }

    @Test func managerAddsGrantsAndRotates() async throws {
        let setup = try await SharedSetup.make("manager")
        let host = try await setup.save("manager.example.com", on: setup.owner)
        let (manager, managerId) = try await setup.add("manager-g@example.com", role: .manager)
        setup.owner.api.setOffline(true) // the manager's app is the only granter online
        let (member, memberId) = try await setup.add("manager-m@example.com", role: .editor, by: manager)
        setup.owner.api.setOffline(false)
        #expect(await setup.member(memberId)?.grant?.granterId == managerId)
        #expect(await setup.pinKind(by: memberId, about: managerId) == .tofu)
        #expect(try await member.snapshot(setup.vault.id).hosts[host.id] != nil)

        try await manager.repo.rotateKeys(of: setup.vault.id)
        let state = try #require(await setup.server.vaultState(setup.vaultId))
        #expect(state.keyVersion == 2)
        #expect(state.members.allSatisfy { $0.state == .active && $0.grant?.granterId == managerId && $0.grant?.keyVersion == 2 })
        try await setup.owner.sync()
        try await member.sync()
        #expect(try await setup.phase(setup.owner) == .synced)
        #expect(await setup.pinKind(by: setup.ownerId, about: managerId) == .tofu)
        let second = try await setup.save("after-rotation.example.com", on: member)
        try await setup.owner.sync()
        #expect(try await setup.owner.snapshot(setup.vault.id).hosts[second.id] != nil)
    }

    @Test func memberWithAChangedKeyIsSkippedAndSetBackToPending() async throws {
        let setup = try await SharedSetup.make("changed")
        _ = try await setup.save("changed.example.com", on: setup.owner)
        let (member, memberId) = try await setup.add("changed-member@example.com")
        await setup.server.replaceIdentityKey(of: memberId, with: SharedSetup.strangerKey())
        #expect(try await setup.keyStatus(of: memberId, seenBy: setup.owner) == .keyChanged)

        try await setup.owner.repo.rotateKeys(of: setup.vault.id)
        let state = try #require(await setup.server.vaultState(setup.vaultId))
        #expect(state.keyVersion == 2)
        #expect(state.member(memberId)?.state == .pending)
        #expect(state.member(memberId)?.grant == nil)
        // Granting skips them (the pin no longer matches); no TOFU over the old pin.
        try await setup.owner.sync()
        #expect(await setup.member(memberId)?.state == .pending)
        #expect(await setup.pinKind(by: setup.ownerId, about: memberId) == .tofu)
        member.api.setEventsMuted(true)
        try await member.sync()
        #expect(try await setup.phase(member) == .waitingForAccess)
    }

    @Test func ownerMayParkAManagerWhoseKeyChanged() async throws {
        let setup = try await SharedSetup.make("park-manager")
        _ = try await setup.save("park.example.com", on: setup.owner)
        let (_, managerId) = try await setup.add("park-g@example.com", role: .manager)
        await setup.server.replaceIdentityKey(of: managerId, with: SharedSetup.strangerKey())

        try await setup.owner.repo.rotateKeys(of: setup.vault.id)
        let state = try #require(await setup.server.vaultState(setup.vaultId))
        #expect(state.keyVersion == 2)
        #expect(state.member(managerId)?.state == .pending)
    }

    @Test func managerRotationStopsWhenAnotherManagersKeyChanged() async throws {
        let setup = try await SharedSetup.make("stop-manager")
        _ = try await setup.save("stop.example.com", on: setup.owner)
        let (manager, _) = try await setup.add("stop-g1@example.com", role: .manager)
        let (_, otherId) = try await setup.add("stop-g2@example.com", role: .manager)
        try await manager.sync()
        _ = try await setup.keyStatus(of: otherId, seenBy: manager) // TOFU pin while the key is good
        try await manager.repo.rotateKeys(of: setup.vault.id)       // pins every active member
        await setup.server.replaceIdentityKey(of: otherId, with: SharedSetup.strangerKey())

        await #expect(throws: SyncError.securityKeyChanged(userId: otherId)) {
            try await manager.repo.rotateKeys(of: setup.vault.id)
        }
        let state = try #require(await setup.server.vaultState(setup.vaultId))
        #expect(state.keyVersion == 2)
        #expect(state.member(otherId)?.state == .active)
        guard case .error = try await setup.phase(manager) else { Issue.record("expected an error phase"); return }
    }

    @Test func managerRotationStopsWhenTheOwnersKeyChanged() async throws {
        let setup = try await SharedSetup.make("stop-owner")
        _ = try await setup.save("stop-owner.example.com", on: setup.owner)
        let (manager, _) = try await setup.add("stop-owner-g@example.com", role: .manager)
        try await manager.repo.rotateKeys(of: setup.vault.id) // pins the owner
        await setup.server.replaceIdentityKey(of: setup.ownerId, with: SharedSetup.strangerKey())

        await #expect(throws: SyncError.securityKeyChanged(userId: setup.ownerId)) {
            try await manager.repo.rotateKeys(of: setup.vault.id)
        }
        #expect(try #require(await setup.server.vaultState(setup.vaultId)).keyVersion == 2)
    }

    @Test func serverRefusesToParkTheOwnerOrAManagerForAManager() async throws {
        let setup = try await SharedSetup.make("refuse")
        let (manager, _) = try await setup.add("refuse-g@example.com", role: .manager)
        let (_, otherId) = try await setup.add("refuse-g2@example.com", role: .manager)
        let proof = try #require(try manager.keyStore.loadAccountKey()).accountKey.ownerProof
        for (parked, code) in [(setup.ownerId, APIErrorCode.validationError), (otherId, .ownerOnly)] {
            let body = APIRotateVaultRequest(fromKeyVersion: 1, keyVersion: 2, grants: [], pendingUserIds: [parked], items: [])
            do {
                _ = try await manager.api.rotateVault(vaultId: setup.vault.id.rawValue, body, proof: proof)
                Issue.record("rotation parking \(parked) was accepted")
            } catch let error as APIError {
                #expect(error.code == code)
                #expect(error.status == (code == .ownerOnly ? 403 : 400))
            }
        }
    }

    @Test func grantFromAGranterWhoseKeyChangedIsNotOpened() async throws {
        let setup = try await SharedSetup.make("granter")
        let (manager, managerId) = try await setup.add("granter-g@example.com", role: .manager)
        setup.owner.api.setOffline(true)
        let (member, _) = try await setup.add("granter-m@example.com", role: .editor, by: manager)
        #expect(try await setup.phase(member) == .synced)

        await setup.server.replaceIdentityKey(of: managerId, with: SharedSetup.strangerKey())
        try await manager.repo.rotateKeys(of: setup.vault.id)
        try await member.sync()
        #expect(try await setup.phase(member) == .granterKeyChanged(userId: managerId))
        #expect(try await member.repo.status(of: setup.vault.id)?.readOnly == true)
        #expect(try await setup.keyStatus(of: managerId, seenBy: member) == .keyChanged)
    }

    @Test func ownerTransfersOwnership() async throws {
        let setup = try await SharedSetup.make("transfer")
        let (member, memberId) = try await setup.add("transfer-member@example.com")
        let notes = try await member.repo.notifications()
        await #expect(throws: FakeServer.fail(409, .memberState)) {
            try await setup.owner.repo.transferOwnership(of: setup.vault.id, to: setup.ownerId)
        }
        try await setup.owner.repo.transferOwnership(of: setup.vault.id, to: memberId)
        let state = try #require(await setup.server.vaultState(setup.vaultId))
        #expect(state.ownerId == memberId)
        #expect(state.entry(.user, setup.ownerId)?.role == .manager)
        #expect(state.entry(.user, memberId) == nil)
        #expect(!state.rotationPending)
        #expect(try await setup.owner.repo.role(in: setup.vault.id) == .manager)

        var received = false
        for await note in notes {
            if case let .ownerChanged(vaultId, ownerId) = note, vaultId == setup.vaultId, ownerId == memberId {
                received = true
                break
            }
        }
        #expect(received)
        try await member.sync()
        #expect(try await member.repo.role(in: setup.vault.id) == .owner)
    }

    @Test func successionPassesOwnershipAndRotates() async throws {
        let setup = try await SharedSetup.make("succession")
        _ = try await setup.save("succession.example.com", on: setup.owner)
        let (editor, _) = try await setup.add("succession-e@example.com", role: .editor)
        let (manager, managerId) = try await setup.add("succession-g@example.com", role: .manager)
        setup.owner.api.setOffline(true)
        await setup.server.removeFromWorkspace(setup.ownerId)
        let state = try #require(await setup.server.vaultState(setup.vaultId))
        #expect(state.ownerId == managerId)
        #expect(state.rotationPending)
        try await manager.sync()
        let rotated = try #require(await setup.server.vaultState(setup.vaultId))
        #expect(rotated.keyVersion == 2 && !rotated.rotationPending)
        #expect(rotated.member(setup.ownerId) == nil)
        try await editor.sync()
        #expect(try await setup.phase(editor) == .synced)
        #expect(try await editor.snapshot(setup.vault.id).hosts.count == 1)
    }

    @Test func directoryPagesWithACursor() async throws {
        let setup = try await SharedSetup.make("dir")
        _ = try await SharedSetup.person(setup.server, "dir-a@example.com")
        _ = try await SharedSetup.person(setup.server, "dir-b@example.com")
        await setup.server.createTeam(name: "Alpha")
        await setup.server.createTeam(name: "Beta")
        await setup.server.createTeam(name: "Gamma")
        let first = try await setup.owner.repo.directoryMembers(query: nil, cursor: nil)
        #expect(first.items.count == 2)
        let second = try await setup.owner.repo.directoryMembers(query: nil, cursor: first.nextCursor)
        #expect(second.items.count == 1 && second.nextCursor == nil)
        #expect(Set((first.items + second.items).map(\.email)).count == 3)
        #expect(try await setup.owner.repo.directoryMembers(query: "dir-b", cursor: nil).items.map(\.email) == ["dir-b@example.com"])
        let teams = try await setup.owner.repo.directoryTeams(query: "a", cursor: nil)
        #expect(teams.items.map(\.name) == ["Alpha", "Beta"])
        #expect(teams.nextCursor != nil)
    }
}
