import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing
import VaultCrypto

/// The optional security-code verification (`docs/E2E-vaults.md` §7, `docs/api-sharing.md`
/// "Verifications"): commit-then-reveal, rounds, and `verified` pins.
@MainActor
@Suite struct VerificationTests {
    struct Pair {
        let setup: SharedSetup
        let member: TestDevice
        let memberId: String
        let initiator: VerificationFlow
        let responder: VerificationFlow
    }

    /// Owner + member (TOFU pins both ways), and a verification started by the owner.
    static func pair(_ prefix: String, startInitiator: Bool = true) async throws -> Pair {
        let setup = try await SharedSetup.make(prefix)
        let (member, memberId) = try await setup.add("\(prefix)-member@example.com")
        let verification = try await setup.owner.repo.startVerification(with: memberId, in: setup.vault.id)
        let incoming = try #require(try await member.repo.verifications().incoming.first { $0.id == verification.id })
        let initiator = try await setup.owner.repo.verificationFlow(for: verification)
        let responder = try await member.repo.verificationFlow(for: incoming)
        #expect(initiator.role == .initiator && responder.role == .responder)
        #expect(responder.state == .incoming && initiator.state == .waitingForOther)
        #expect(responder.otherName == initiator.verification.initiatorName)
        initiator.pollInterval = .milliseconds(20)
        responder.pollInterval = .milliseconds(20)
        if startInitiator { initiator.start() }
        return Pair(setup: setup, member: member, memberId: memberId, initiator: initiator, responder: responder)
    }

    static func codes(_ pair: Pair) async throws -> (String, String) {
        try await Harness.waitUntil("both codes") {
            if case .showCode = pair.initiator.state, case .showCode = pair.responder.state { return true }
            return false
        }
        guard case let .showCode(first) = pair.initiator.state, case let .showCode(second) = pair.responder.state else {
            throw CancellationError()
        }
        return (first, second)
    }

    @Test func completedVerificationUpgradesBothPinsToVerified() async throws {
        let pair = try await Self.pair("verify")
        let setup = pair.setup
        await pair.responder.accept()
        let (initiatorCode, responderCode) = try await Self.codes(pair)
        #expect(initiatorCode == responderCode)
        #expect(initiatorCode.count == 6, "\(initiatorCode)")
        await pair.initiator.confirmCodesMatch()
        #expect(pair.initiator.state == .waitingForOtherConfirm)
        await pair.responder.confirmCodesMatch()
        try await Harness.waitUntil("completed") { pair.initiator.state == .completed && pair.responder.state == .completed }

        #expect(await setup.pinKind(by: setup.ownerId, about: pair.memberId) == .verified)
        #expect(await setup.pinKind(by: pair.memberId, about: setup.ownerId) == .verified)
        #expect(try await setup.keyStatus(of: pair.memberId, seenBy: setup.owner) == .verified)
        #expect(try await setup.keyStatus(of: setup.ownerId, seenBy: pair.member) == .verified)
        #expect(try await setup.owner.repo.verifications().outgoing.first?.status == .completed)

        // Later key needs (rotation, re-grants) use the verified pin and never write a TOFU one.
        try await setup.owner.repo.rotateKeys(of: setup.vault.id)
        try await pair.member.sync()
        #expect(try await setup.phase(pair.member) == .synced)
        #expect(await setup.pinKind(by: setup.ownerId, about: pair.memberId) == .verified)
        #expect(await setup.pinKind(by: pair.memberId, about: setup.ownerId) == .verified)
    }

    @Test func aVerifiedPinThatDoesNotOpenIsNeverReplacedByTofu() async throws {
        let pair = try await Self.pair("tamper")
        let setup = pair.setup
        await pair.responder.accept()
        _ = try await Self.codes(pair)
        await pair.initiator.confirmCodesMatch()
        await pair.responder.confirmCodesMatch()
        try await Harness.waitUntil("completed") { pair.initiator.state == .completed }

        // The server swaps in a pin sealed under the other label (a TOFU pin presented as verified).
        let memberKey = try #require(await setup.server.users[pair.memberId]?.bundle?.identityPublicKey)
        let tofu = try await setup.owner.repo.tofuPin(about: pair.memberId, publicKey: memberKey, vaultId: setup.vaultId)
        await setup.server.tamperPin(vaultId: setup.vaultId, pinner: setup.ownerId, subject: pair.memberId, pin: tofu)
        #expect(try await setup.keyStatus(of: pair.memberId, seenBy: setup.owner) == .keyChanged)
        try await setup.owner.repo.rotateKeys(of: setup.vault.id)
        let stored = await setup.server.storedPin(vaultId: setup.vaultId, pinner: setup.ownerId, subject: pair.memberId)
        #expect(stored?.kind == .verified && stored?.pin == tofu)
        #expect(await setup.member(pair.memberId)?.state == .pending)
    }

    @Test func codesDontMatchStartsANewRound() async throws {
        let pair = try await Self.pair("mismatch")
        await pair.responder.accept()
        _ = try await Self.codes(pair)
        await pair.initiator.codesDontMatch()
        #expect(pair.initiator.state == .waitingForOther)
        try await Harness.waitUntil("responder back to incoming") { pair.responder.state == .incoming }
        #expect(pair.responder.verification.round == 2, "\(pair.responder.verification.round) \(pair.responder.verification.status)")

        await pair.responder.accept()
        _ = try await Self.codes(pair)
        await pair.responder.codesDontMatch()
        #expect(pair.responder.state == .incoming)
        try await Harness.waitUntil("initiator back to waiting") { pair.initiator.state == .waitingForOther }

        await pair.responder.accept()
        let (first, second) = try await Self.codes(pair)
        #expect(first == second)
        await pair.initiator.confirmCodesMatch()
        await pair.responder.confirmCodesMatch()
        try await Harness.waitUntil("completed") { pair.initiator.state == .completed && pair.responder.state == .completed }
        #expect(pair.initiator.verification.round == 3, "\(pair.initiator.verification.round)")
    }

    @Test func aRoundChangeBeforeConfirmingAborts() async throws {
        let pair = try await Self.pair("round")
        await pair.responder.accept()
        _ = try await Self.codes(pair)
        pair.initiator.stop()
        pair.responder.stop()
        _ = try await pair.member.api.restartVerification(id: pair.responder.verification.id)
        await pair.initiator.confirmCodesMatch()
        #expect(pair.initiator.state == .failed(.verificationRoundChanged))
        await pair.responder.confirmCodesMatch()
        #expect(pair.responder.state == .failed(.verificationRoundChanged))
        let setup = pair.setup
        #expect(await setup.pinKind(by: setup.ownerId, about: pair.memberId) == .tofu)
    }

    @Test func aRevealThatDoesNotOpenTheCommitmentAborts() async throws {
        let pair = try await Self.pair("commit", startInitiator: false)
        let id = pair.initiator.verification.id
        await pair.initiator.step()
        await pair.responder.accept()
        await pair.initiator.step()
        #expect(await pair.setup.server.verificationState(id)?.status == .responded)
        try await Harness.waitUntil("revealed") { await pair.setup.server.verificationState(id)?.status == .revealed }
        await pair.setup.server.tamperVerification(id) { $0.responderNonce = Data(repeating: 7, count: 32).base64URLString }
        await pair.initiator.step()
        #expect(pair.initiator.state == .failed(.commitmentMismatch))
        let after = try #require(await pair.setup.server.verificationState(id))
        #expect(after.status == .pending && after.round == 2)
    }

    @Test func aSubstitutedKeyIsCaughtAgainstThePin() async throws {
        let pair = try await Self.pair("subst")
        await pair.setup.server.replaceIdentityKey(of: pair.memberId, with: SharedSetup.strangerKey())
        await pair.responder.accept()
        try await Harness.waitUntil("initiator failed") { pair.initiator.state == .failed(.securityKeyChanged(userId: pair.memberId)) }
    }

    @Test func theServerAloneCannotCompleteAVerification() async throws {
        let pair = try await Self.pair("server-says", startInitiator: false)
        let id = pair.initiator.verification.id
        await pair.setup.server.tamperVerification(id) { $0.status = .completed }
        await pair.initiator.step()
        #expect(pair.initiator.state == .failed(.verificationNotCompared))

        // Also when it is opened as already completed.
        let done = try #require(await pair.setup.server.verificationState(id))
        let opened = try await pair.member.repo.verificationFlow(for: done)
        #expect(opened.state == .waitingForOther)
        await opened.step()
        #expect(opened.state == .failed(.verificationNotCompared))
    }

    @Test func aCompletedVerificationOpensAsCompletedByThePin() async throws {
        let pair = try await Self.pair("opened-again")
        await pair.responder.accept()
        _ = try await Self.codes(pair)
        await pair.initiator.confirmCodesMatch()
        await pair.responder.confirmCodesMatch()
        try await Harness.waitUntil("completed") { pair.initiator.state == .completed }
        let done = try #require(await pair.setup.server.verificationState(pair.initiator.verification.id))
        let opened = try await pair.setup.owner.repo.verificationFlow(for: done)
        await opened.step()
        #expect(opened.state == .completed)
    }

    @Test(arguments: [false, true]) func aFailedVerificationStartsOver(isOver: Bool) async throws {
        let pair = try await Self.pair("start-over-\(isOver)", startInitiator: false)
        let id = pair.initiator.verification.id
        await pair.setup.server.tamperVerification(id) { $0.status = .completed }
        await pair.initiator.step()
        #expect(pair.initiator.state == .failed(.verificationNotCompared))
        if !isOver { await pair.setup.server.tamperVerification(id) { $0.status = .accepted } }

        let next = try await pair.setup.owner.repo.startVerificationOver(pair.initiator.verification)
        #expect((next.id == id) == !isOver)
        #expect(next.status == .pending && next.responderId == pair.memberId)
        let initiator = try await pair.setup.owner.repo.verificationFlow(for: next)
        let responder = try await pair.member.repo.verificationFlow(for: next)
        initiator.pollInterval = .milliseconds(20)
        responder.pollInterval = .milliseconds(20)
        initiator.start()
        await responder.accept()
        let again = Pair(setup: pair.setup, member: pair.member, memberId: pair.memberId, initiator: initiator, responder: responder)
        let (first, second) = try await Self.codes(again)
        #expect(first == second)
        initiator.stop()
        responder.stop()
    }

    @Test func declineAndCancelEndTheVerification() async throws {
        let pair = try await Self.pair("decline")
        let notes = try await pair.setup.owner.repo.notifications()
        await pair.responder.decline()
        #expect(pair.responder.state == .ended(.declined))
        try await Harness.waitUntil("initiator ended") { pair.initiator.state == .ended(.declined) }
        for await note in notes {
            if case let .verification(_, _, status, _) = note, status == .declined { break }
        }

        let setup = pair.setup
        let again = try await setup.owner.repo.startVerification(with: pair.memberId, in: setup.vault.id)
        let flow = try await setup.owner.repo.verificationFlow(for: again)
        await #expect(throws: FakeServer.fail(409, .verificationOpen, verificationId: again.id)) {
            _ = try await setup.owner.repo.startVerification(with: pair.memberId, in: setup.vault.id)
        }
        await flow.cancel()
        #expect(flow.state == .ended(.cancelled))
        #expect(await setup.server.verificationState(again.id)?.status == .cancelled)
    }
}

extension SyncedVaultRepository {
    /// Test helper: a well-formed pin about `subjectId` sealed under the `tofu` label.
    func tofuPin(about subjectId: String, publicKey: String, vaultId: String) throws -> String {
        try pin(.tofu, about: subjectId, publicKey: publicKey, vaultId: vaultId)
    }

    func pin(_ kind: Pin.Kind, about subjectId: String, publicKey: String, vaultId: String) throws -> String {
        try Pin.seal(
            kind: kind, accountKey: context.accountKey, vaultId: ObjectId(vaultId), subjectUserId: ObjectId(subjectId),
            subjectPublicKey: Codec.bytes(publicKey, "key")
        ).base64URLString
    }
}
