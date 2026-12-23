import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing
import VaultCrypto

/// Which vault key counts (`docs/E2E-vaults.md` §6.4), and what a vault shows without it.
@Suite struct VaultKeyTests {
    @Test func theHighestKeyVersionOutlivesTheVaultLeavingTheList() async throws {
        let setup = try await SharedSetup.make("key-hidden")
        let (member, memberId) = try await setup.add("key-hidden-m@example.com")
        let first = await setup.member(memberId)?.grant
        try await setup.owner.repo.rotateKeys(of: setup.vault.id)
        try await member.sync()
        setup.owner.api.setOffline(true)
        var vault = try #require(await setup.server.hide(setup.vaultId))
        try await member.sync()
        vault.keyVersion = 1
        await setup.server.show(vault)
        await setup.server.setGrant(first, vaultId: setup.vaultId, userId: memberId)
        try await member.sync()
        #expect(try await setup.phase(member) == .keyRolledBack)
        await #expect(throws: SyncError.readOnly(setup.vault.id)) {
            try await member.repo.save(.host(Host(vaultID: setup.vault.id, address: "old-key.example.com")))
        }
    }

    @Test func aGoodGrantEndsKeyRolledBack() async throws {
        let setup = try await SharedSetup.make("key-good")
        let (member, memberId) = try await setup.add("key-good-m@example.com")
        let first = await setup.member(memberId)?.grant
        try await setup.owner.repo.rotateKeys(of: setup.vault.id)
        try await member.sync()
        let good = await setup.member(memberId)?.grant
        await setup.server.setGrant(first, vaultId: setup.vaultId, userId: memberId)
        try await member.sync()
        #expect(try await setup.phase(member) == .keyRolledBack)
        await setup.server.setGrant(good, vaultId: setup.vaultId, userId: memberId)
        try await member.sync()
        #expect(try await setup.phase(member) == .synced)
    }

    @Test func aGrantersKeyThatIsRightAgainOpensTheSameGrant() async throws {
        let setup = try await SharedSetup.make("key-granter")
        let (member, memberId) = try await setup.add("key-granter-m@example.com")
        let ownerKey = try #require(await setup.server.users[setup.ownerId]?.bundle?.identityPublicKey)
        member.api.setOffline(true)
        try await setup.owner.repo.rotateKeys(of: setup.vault.id)
        setup.owner.api.setOffline(true)
        await setup.server.replaceIdentityKey(of: setup.ownerId, with: SharedSetup.strangerKey())
        member.api.setOffline(false)
        try await member.sync()
        #expect(try await setup.phase(member) == .granterKeyChanged(userId: setup.ownerId))
        await setup.server.replaceIdentityKey(of: setup.ownerId, with: ownerKey)
        try await member.sync()
        #expect(try await setup.phase(member) == .synced)
        #expect(await setup.member(memberId)?.grant?.keyVersion == 2)
    }

    @Test func aVaultRotatedWithoutThisMemberWaitsForItsKey() async throws {
        let setup = try await SharedSetup.make("key-waits")
        let (member, memberId) = try await setup.add("key-waits-m@example.com")
        let first = await setup.member(memberId)?.grant
        member.api.setOffline(true)
        try await setup.owner.repo.rotateKeys(of: setup.vault.id) // No items: nothing to pull says so.
        await setup.server.setGrant(first, vaultId: setup.vaultId, userId: memberId)
        member.api.setOffline(false)
        try await member.sync()
        #expect(try await setup.phase(member) == .waitingForKey)
        #expect(try await member.repo.status(of: setup.vault.id)?.isFullySynced == false)
    }

    @Test func aRotationToTryLaterDoesNotKeepTheVaultRotating() async throws {
        let setup = try await SharedSetup.make("key-later")
        let (_, memberId) = try await setup.add("key-later-m@example.com")
        await setup.server.refuseRotation(of: setup.vaultId, with: APIError(status: 429, code: .unknown, retryAfter: 1))
        try? await setup.owner.repo.removeAccess(.user, id: memberId, from: setup.vault.id)
        try? await setup.owner.sync()
        #expect(try await setup.phase(setup.owner) != .rotating)
        await setup.server.finishRotation(of: setup.vaultId)
        try await Task.sleep(for: .seconds(1.2))
        try await setup.owner.sync()
        #expect(try await setup.phase(setup.owner) == .synced)
    }

    @Test func oneVaultThatCannotRotateDoesNotStopTheOthers() async throws {
        let setup = try await SharedSetup.make("key-others")
        let repo = try await setup.owner.repo
        let (_, memberId) = try await setup.add("key-others-m@example.com")
        let other = try await repo.createSharedVault(name: "Other")
        try await repo.addAccess(.user, id: memberId, role: .editor, to: other.id)
        // The first one in the order of the rounds.
        let refused = min(setup.vaultId, other.id.rawValue)
        await setup.server.refuseRotation(of: refused)
        setup.owner.api.setOffline(true)
        let caller = try Caller(userId: setup.ownerId, deviceId: #require(await setup.server.devices.values.first { $0.userId == setup.ownerId }?.id))
        for vaultId in [setup.vaultId, other.id.rawValue] {
            try await setup.server.deleteAccess(caller, vaultId: vaultId, type: .user, id: memberId)
        }
        setup.owner.api.setOffline(false)
        try await setup.owner.sync()
        for vault in [setup.vault.id, other.id] {
            let isRefused = vault.rawValue == refused
            #expect(await setup.server.vaultState(vault.rawValue)?.keyVersion == (isRefused ? 1 : 2))
            let phase = try #require(await repo.status(of: vault)?.phase)
            if isRefused, case .error = phase { continue }
            #expect(phase == .synced)
        }
    }
}
