import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing
import VaultCrypto

/// Shared vaults (`docs/E2E.md` §6–§9): invitations with code comparison, roles, removal and
/// key rotation.
@MainActor
@Suite struct SharingTests {
    struct Team {
        let server: FakeServer
        let owner: TestDevice
        let member: TestDevice
        let vault: Vault
        let memberId: String
    }

    static func team(_ prefix: String, role: APIRole = .editor) async throws -> Team {
        let server = FakeServer()
        let (owner, _) = try await Harness.account(server, email: "\(prefix)-owner@example.com")
        let (member, _) = try await Harness.account(server, email: "\(prefix)-member@example.com")
        let vault = try await owner.repo.createSharedVault(name: "Team \(prefix)")
        try await share(owner: owner, member: member, email: "\(prefix)-member@example.com", role: role, vault: vault)
        let memberId = try #require(member.api.storedTokens()?.userId)
        return Team(server: server, owner: owner, member: member, vault: vault, memberId: memberId)
    }

    typealias Flows = (owner: OwnerInvitationFlow, invitee: InviteeInvitationFlow)

    static func startFlows(owner: TestDevice, member: TestDevice, email: String, role: APIRole, vault: Vault) async throws -> Flows {
        let ownerRepo = try await owner.repo
        let memberRepo = try await member.repo
        let invitation = try await ownerRepo.invite(email: email, role: role, to: vault.id)
        let incoming = try #require(try await memberRepo.invitations().incoming.first { $0.id == invitation.id })
        #expect(incoming.status == .pending)
        let ownerFlow = ownerRepo.ownerInvitationFlow(for: invitation)
        let inviteeFlow = memberRepo.inviteeInvitationFlow(for: incoming)
        ownerFlow.pollInterval = .milliseconds(20)
        inviteeFlow.pollInterval = .milliseconds(20)
        ownerFlow.start()
        await inviteeFlow.accept()
        return (ownerFlow, inviteeFlow)
    }

    /// Both sides reach `showCode`; returns the two codes.
    static func codes(_ flows: Flows) async throws -> (String, String) {
        try await Harness.waitUntil("both codes") {
            if case .showCode = flows.owner.state, case .showCode = flows.invitee.state { return true }
            return false
        }
        guard case let .showCode(ownerCode) = flows.owner.state, case let .showCode(inviteeCode) = flows.invitee.state else {
            throw CancellationError()
        }
        return (ownerCode, inviteeCode)
    }

    static func confirm(_ flows: Flows) async throws {
        await flows.owner.confirmCodesMatch()
        await flows.invitee.confirmCodesMatch()
        try await Harness.waitUntil("both completed") { flows.owner.state == .completed && flows.invitee.state == .completed }
    }

    static func share(owner: TestDevice, member: TestDevice, email: String, role: APIRole, vault: Vault) async throws {
        let flows = try await startFlows(owner: owner, member: member, email: email, role: role, vault: vault)
        let (ownerCode, inviteeCode) = try await codes(flows)
        #expect(ownerCode == inviteeCode)
        try await confirm(flows)
        try await owner.sync()
        try await member.sync()
    }

    // MARK: Tests

    @Test func invitedMemberReadsAndWrites() async throws {
        let team = try await Self.team("rw")
        let host = Host(vaultID: team.vault.id, address: "team.example.com", label: "Team host")
        try await team.owner.repo.save(.host(host))
        try await team.owner.sync()
        try await team.member.sync()
        #expect(try await team.member.snapshot(team.vault.id).hosts[host.id]?.label == "Team host")
        #expect(try await team.member.repo.status(of: team.vault.id)?.readOnly == false)

        var edited = try #require(try await team.member.snapshot(team.vault.id).hosts[host.id])
        edited.username = "member-edit"
        try await team.member.repo.save(.host(edited))
        try await team.member.sync()
        try await team.owner.sync()
        #expect(try await team.owner.snapshot(team.vault.id).hosts[host.id]?.username == "member-edit")

        let ownerView = try await team.owner.repo.members(of: team.vault.id)
        #expect(ownerView.first { $0.userId == team.memberId }?.keyStatus == .verified)
        let memberView = try await team.member.repo.members(of: team.vault.id)
        #expect(memberView.first { $0.role == .owner }?.keyStatus == .verified)
    }

    @Test func codesDontMatchRestartsTheRound() async throws {
        let server = FakeServer()
        let (owner, _) = try await Harness.account(server, email: "mismatch-owner@example.com")
        let (member, _) = try await Harness.account(server, email: "mismatch-member@example.com")
        let vault = try await owner.repo.createSharedVault(name: "Mismatch")
        let flows = try await Self.startFlows(owner: owner, member: member, email: "mismatch-member@example.com", role: .editor, vault: vault)
        _ = try await Self.codes(flows)

        await flows.owner.codesDontMatch()
        #expect(flows.owner.state == .waitingForInvitee)
        try await Harness.waitUntil("invitee back to invited") { flows.invitee.state == .invited }
        #expect(await server.invitations[flows.owner.invitation.id]?.status == .pending)
        #expect(await server.vaultState(vault.id.rawValue)?.members.count == 1)

        await flows.invitee.accept()
        let (ownerCode, inviteeCode) = try await Self.codes(flows)
        #expect(ownerCode == inviteeCode)
        await flows.invitee.codesDontMatch()
        #expect(flows.invitee.state == .invited)
        try await Harness.waitUntil("owner back to waiting") { flows.owner.state == .waitingForInvitee }

        await flows.invitee.accept()
        _ = try await Self.codes(flows)
        try await Self.confirm(flows)
        try await member.sync()
        #expect(try await member.repo.vaults().contains { $0.id == vault.id })
    }

    @Test func viewerCannotWrite() async throws {
        let team = try await Self.team("viewer", role: .viewer)
        #expect(try await team.member.repo.status(of: team.vault.id)?.readOnly == true)
        await #expect(throws: VaultRepositoryError.readOnly(team.vault.id)) {
            try await team.member.repo.save(.host(Host(vaultID: team.vault.id, address: "nope.example.com")))
        }
    }

    @Test func writesQueuedBeforeADowngradeAreRefused() async throws {
        let team = try await Self.team("downgrade")
        let host = Host(vaultID: team.vault.id, address: "downgrade.example.com", label: "Before")
        try await team.owner.repo.save(.host(host))
        try await team.owner.sync()
        try await team.member.sync()

        team.member.api.setOffline(true)
        var edited = try #require(try await team.member.snapshot(team.vault.id).hosts[host.id])
        edited.label = "Queued by member"
        try await team.member.repo.save(.host(edited))
        try await team.owner.repo.setRole(.viewer, for: team.memberId, in: team.vault.id)
        team.member.api.setOffline(false)
        try await team.member.sync()

        let orphaned = try await team.member.repo.orphanedChanges()
        #expect(orphaned.count == 1)
        #expect(orphaned.first?.lostAccess == false)
        #expect(orphaned.first?.items.first?.id == host.id)
        try await team.owner.sync()
        #expect(try await team.owner.snapshot(team.vault.id).hosts[host.id]?.label == "Before")
    }

    @Test func removingAMemberRotatesAndCutsAccess() async throws {
        let team = try await Self.team("remove")
        let host = Host(vaultID: team.vault.id, address: "rotate.example.com", label: "Before removal")
        try await team.owner.repo.save(.host(host))
        try await team.owner.sync()
        try await team.member.sync()
        let revBefore = await team.server.items(of: team.vault.id.rawValue).first { $0.id == host.id.string }?.rev ?? 0

        team.member.api.setOffline(true)
        var edited = try #require(try await team.member.snapshot(team.vault.id).hosts[host.id])
        edited.label = "Edited after removal"
        try await team.member.repo.save(.host(edited))

        try await team.owner.repo.removeMember(team.memberId, from: team.vault.id)
        let state = try #require(await team.server.vaultState(team.vault.id.rawValue))
        #expect(state.keyVersion == 2)
        #expect(!state.rotationPending)
        #expect(state.members.map(\.userId) == [try #require(team.owner.api.storedTokens()?.userId)])
        let live = state.items.values.filter { !$0.deleted }
        #expect(live.allSatisfy { $0.keyVersion == 2 })
        #expect(live.first { $0.id == host.id.string }?.rev == revBefore + 1)

        let secret = Host(vaultID: team.vault.id, address: "after.example.com", password: "after-removal-secret")
        try await team.owner.repo.save(.host(secret))
        try await team.owner.sync()
        #expect(try await team.owner.snapshot(team.vault.id).hosts.count == 2)

        team.member.api.setOffline(false)
        try await team.member.sync()
        #expect(try await !team.member.repo.vaults().contains { $0.id == team.vault.id })
        let orphaned = try await team.member.repo.orphanedChanges()
        #expect(orphaned.first?.lostAccess == true)
        guard case let .host(orphanHost)? = orphaned.first?.items.first else {
            Issue.record("orphaned edit missing")
            return
        }
        #expect(orphanHost.label == "Edited after removal")
        await #expect(throws: APIError.self) { _ = try await team.member.api.changes(vaultId: team.vault.id.rawValue, cursor: 0, limit: nil) }

        // Even with the blob, the old key does not open what was written after the removal.
        let oldKey = try #require(try await team.member.repo.runtimes[team.vault.id]?.keys[1])
        let envelope = try #require(await team.server.items(of: team.vault.id.rawValue).first { $0.id == secret.id.string })
        let blob = try #require(envelope.blob.flatMap { Data(base64URL: $0) })
        let cipher = try ItemCipher(vaultId: Codec.vaultObjectId(team.vault.id), vaultKey: oldKey)
        #expect(throws: (any Error).self) { _ = try ItemCodec.open(blob, itemId: secret.id, keyVersion: envelope.keyVersion, cipher: cipher) }

        try await team.member.repo.discardOrphanedChanges(of: team.vault.id)
        #expect(try await team.member.repo.orphanedChanges().isEmpty)
    }

    @Test func leavingTriggersTheOwnersRotation() async throws {
        let team = try await Self.team("leave")
        try await team.owner.repo.save(.host(Host(vaultID: team.vault.id, address: "leave.example.com")))
        try await team.owner.sync()
        try await team.member.repo.leave(team.vault.id)
        #expect(await team.server.vaultState(team.vault.id.rawValue)?.rotationPending == true)
        #expect(try await !team.member.repo.vaults().contains { $0.id == team.vault.id })

        try await team.owner.sync()
        let state = try #require(await team.server.vaultState(team.vault.id.rawValue))
        #expect(!state.rotationPending)
        #expect(state.keyVersion == 2)
        #expect(state.members.count == 1)
        #expect(try await team.owner.snapshot(team.vault.id).hosts.count == 1)
        #expect(try await team.owner.repo.status(of: team.vault.id)?.readOnly == false)
    }

    @Test func itemsUnderANewerKeyWaitForTheGrant() async throws {
        let team = try await Self.team("newer")
        let first = Host(vaultID: team.vault.id, address: "v1.example.com")
        try await team.owner.repo.save(.host(first))
        try await team.owner.sync()
        try await team.member.sync()
        let cursorBefore = try #require(try await team.member.repo.runtimes[team.vault.id]?.cursor)

        await team.server.withholdGrant(vaultId: team.vault.id.rawValue, userId: team.memberId)
        try await team.owner.repo.rotateKeys(of: team.vault.id)
        let second = Host(vaultID: team.vault.id, address: "v2.example.com")
        try await team.owner.repo.save(.host(second))
        try await team.owner.sync()
        let changeSeq = try #require(await team.server.vaultState(team.vault.id.rawValue)?.changeSeq)

        try await team.member.sync()
        let waiting = try #require(try await team.member.repo.status(of: team.vault.id))
        #expect(waiting.phase == .waitingForKey)
        #expect(waiting.readOnly)
        let stuckCursor = try #require(try await team.member.repo.runtimes[team.vault.id]?.cursor)
        #expect(stuckCursor == cursorBefore)
        #expect(stuckCursor < changeSeq)
        #expect(waiting.showsStaleItems)
        // The last accepted state stays visible (E2E §8.4): never an empty vault mid-rotation.
        let stale = try await team.member.snapshot(team.vault.id)
        #expect(stale.hosts[first.id]?.address == "v1.example.com")
        #expect(stale.hosts[second.id] == nil)
        // Writes are refused with a typed error the UI can explain.
        var edit = try #require(stale.hosts[first.id])
        edit.label = "edited while waiting"
        await #expect(throws: SyncError.waitingForKey(team.vault.id)) { try await team.member.repo.save(.host(edit)) }
        #expect(try await team.member.repo.status(of: team.vault.id)?.pendingChanges == 0)

        await team.server.releaseGrant(vaultId: team.vault.id.rawValue, userId: team.memberId)
        try await team.member.sync()
        #expect(try await team.member.repo.runtimes[team.vault.id]?.cursor == changeSeq)
        let snapshot = try await team.member.snapshot(team.vault.id)
        #expect(snapshot.hosts[second.id] != nil)
        #expect(snapshot.hosts[first.id] != nil)
        let synced = try #require(try await team.member.repo.status(of: team.vault.id))
        #expect(synced.phase == .synced)
        #expect(!synced.readOnly && !synced.showsStaleItems)
        #expect(snapshot.hosts[first.id]?.label == nil)
        // Writes resume under the new key.
        try await team.member.repo.save(.host(edit))
        try await team.member.sync()
        try await team.owner.sync()
        #expect(try await team.owner.snapshot(team.vault.id).hosts[first.id]?.label == "edited while waiting")
    }
}
