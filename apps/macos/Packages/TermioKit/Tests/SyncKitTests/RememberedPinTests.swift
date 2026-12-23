import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing
import VaultCrypto

/// This device decides whose key it trusts (`docs/E2E-vaults.md` §7.5): the server can hide a pin or
/// swap a key, not make the device forget.
@MainActor
@Suite struct RememberedPinTests {
    private func verifiedPair(_ prefix: String) async throws -> VerificationTests.Pair {
        let pair = try await VerificationTests.pair(prefix)
        await pair.responder.accept()
        _ = try await VerificationTests.codes(pair)
        await pair.initiator.confirmCodesMatch()
        await pair.responder.confirmCodesMatch()
        try await Harness.waitUntil("completed") { pair.initiator.state == .completed }
        return pair
    }

    private func swapKey(of memberId: String, hidingPinIn setup: SharedSetup) async {
        await setup.server.dropPin(vaultId: setup.vaultId, pinner: setup.ownerId, subject: memberId)
        await setup.server.replaceIdentityKey(of: memberId, with: SharedSetup.strangerKey())
    }

    @Test func aVerifiedContactIsNotSwappedWhenTheServerHidesThePin() async throws {
        let pair = try await verifiedPair("pin-verified")
        let setup = pair.setup
        await swapKey(of: pair.memberId, hidingPinIn: setup)
        #expect(try await setup.keyStatus(of: pair.memberId, seenBy: setup.owner) == .keyChanged)
        try await setup.owner.repo.rotateKeys(of: setup.vault.id)
        let entry = await setup.member(pair.memberId)
        #expect(entry?.grant == nil)
        #expect(entry?.state == .pending)
        #expect(await setup.pinKind(by: setup.ownerId, about: pair.memberId) == nil) // And no new pin was written.
    }

    @Test func aContactAcceptedOnFirstUseIsNotSwappedEither() async throws {
        let setup = try await SharedSetup.make("pin-tofu")
        let (_, memberId) = try await setup.add("pin-tofu-m@example.com")
        await swapKey(of: memberId, hidingPinIn: setup)
        try await setup.owner.repo.rotateKeys(of: setup.vault.id)
        #expect(await setup.member(memberId)?.grant == nil)
        #expect(await setup.pinKind(by: setup.ownerId, about: memberId) == nil)
    }

    @Test func aTofuPinOfTheServerDoesNotReplaceTheRememberedOne() async throws {
        let pair = try await verifiedPair("pin-order")
        let setup = pair.setup
        let stranger = SharedSetup.strangerKey()
        let tofu = try await setup.owner.repo.tofuPin(about: pair.memberId, publicKey: stranger, vaultId: setup.vaultId)
        let chosen = try await setup.owner.repo.choosePin(
            APIPin(kind: .tofu, pin: tofu, updatedAt: FakeServer.date), subjectId: pair.memberId, vaultId: setup.vaultId
        )
        #expect(chosen?.kind == .verified)
        #expect(try chosen?.isKeyChanged(Codec.bytes(stranger, "key")) == true)
    }

    @Test func theRememberedPinOutlivesTheVaultAndTheMember() async throws {
        let setup = try await SharedSetup.make("pin-outlives")
        let (_, memberId) = try await setup.add("pin-outlives-m@example.com")
        try await setup.owner.repo.removeAccess(.user, id: memberId, from: setup.vault.id)
        let hidden = try #require(await setup.server.hide(setup.vaultId))
        try await setup.owner.sync()
        #expect(try await setup.owner.repo.vaults().contains { $0.id == setup.vault.id } == false)
        await setup.server.show(hidden)
        await setup.server.replaceIdentityKey(of: memberId, with: SharedSetup.strangerKey())
        try await setup.owner.sync()
        try await setup.owner.repo.addAccess(.user, id: memberId, role: .editor, to: setup.vault.id)
        #expect(await setup.member(memberId)?.state == .pending)
        #expect(try await setup.keyStatus(of: memberId, seenBy: setup.owner) == .keyChanged)
    }

    @Test func forgettingAKeyIsAPersonsDecisionAndTrustsItAgainOnFirstUse() async throws {
        let setup = try await SharedSetup.make("pin-forget")
        let (_, memberId) = try await setup.add("pin-forget-m@example.com")
        await swapKey(of: memberId, hidingPinIn: setup)
        try await setup.owner.repo.rotateKeys(of: setup.vault.id)
        let before = try #require(try await setup.owner.repo.members(of: setup.vault.id).first { $0.userId == memberId })
        #expect(before.keyStatus == .keyChanged && before.canForgetKey)

        try await setup.owner.repo.forgetSecurityKey(of: memberId, in: setup.vault.id)
        try await setup.owner.sync()
        let after = try #require(try await setup.owner.repo.members(of: setup.vault.id).first { $0.userId == memberId })
        #expect(after.keyStatus == .unverified && !after.canForgetKey)
        #expect(await setup.member(memberId)?.state == .active)
        #expect(await setup.pinKind(by: setup.ownerId, about: memberId) == .tofu)
    }

    @Test func aFirstPinDoesNotReplaceAVerifiedOneStoredWhileItWasSent() async throws {
        let setup = try await SharedSetup.make("pin-race")
        let (_, memberId) = try await setup.add("pin-race-m@example.com")
        setup.owner.api.setEventsMuted(true)
        try await setup.owner.sync()
        let repo = try await setup.owner.repo
        try await repo.forgetSecurityKey(of: memberId, in: setup.vault.id)
        try await setup.owner.sync()
        await setup.server.dropPin(vaultId: setup.vaultId, pinner: setup.ownerId, subject: memberId)
        try await repo.cache.write { try $0.deletePin(vaultId: setup.vaultId, subjectId: memberId) }
        let key = try #require(await setup.server.users[memberId]?.bundle?.identityPublicKey)
        let verified = try await Codec.bytes(repo.pin(.verified, about: memberId, publicKey: key, vaultId: setup.vaultId), "pin")
        let vaultId = setup.vaultId
        setup.owner.api.afterNextPin { try await repo.rememberVerifiedPin(verified, about: memberId, vaultId: vaultId) }
        try await repo.rotateKeys(of: setup.vault.id)
        #expect(await setup.pinKind(by: setup.ownerId, about: memberId) == .tofu)
        await setup.server.dropPin(vaultId: setup.vaultId, pinner: setup.ownerId, subject: memberId)
        #expect(try await setup.keyStatus(of: memberId, seenBy: setup.owner) == .verified)
    }

    @Test func aGrantStillOpensWithThePinItWasAcceptedWith() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "synckit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var options = Harness.options
        options.cacheDirectory = directory
        let setup = try await SharedSetup.make("pin-grant")
        let (member, _) = try await Harness.account(setup.server, email: "pin-grant-m@example.com", options: options)
        let memberId = try #require(await member.api.memberId())
        try await setup.owner.repo.addAccess(.user, id: memberId, role: .editor, to: setup.vault.id)
        _ = try await setup.save("pin-grant.example.com", on: setup.owner)
        try await member.sync()
        member.api.setOffline(true)
        try await member.repo.forgetSecurityKey(of: setup.ownerId, in: setup.vault.id)
        try await member.repo.stop()

        let relaunched = AccountSession(api: member.api, keyStore: member.keyStore, options: options)
        try await relaunched.restore()
        let repo = try #require(await relaunched.repository)
        #expect(try await repo.snapshot(of: setup.vault.id).hosts.count == 1)
    }

    @Test func aKeyThatIsNotOnTheCurveIsNoKey() async throws {
        let setup = try await SharedSetup.make("pin-curve")
        let (_, memberId) = try await SharedSetup.person(setup.server, "pin-curve-m@example.com")
        await setup.server.replaceIdentityKey(of: memberId, with: Data(repeating: 4, count: 65).base64URLString)
        try await setup.addWithoutGranting(memberId, role: .editor)
        try await setup.owner.sync()
        #expect(try await setup.phase(setup.owner) == .synced)
        #expect(await setup.member(memberId)?.state == .pending)
    }
}
