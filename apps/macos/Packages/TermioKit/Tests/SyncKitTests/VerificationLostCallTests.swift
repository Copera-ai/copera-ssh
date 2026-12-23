import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing
import VaultCrypto

/// Verification calls whose request or answer was lost, and answers about something else
/// (`docs/E2E-vaults.md` §7.2).
@MainActor
@Suite struct VerificationLostCallTests {
    private func waitForCode(_ flow: VerificationFlow) async throws {
        try await Harness.waitUntil("code") {
            if case .showCode = flow.state { return true }
            return false
        }
    }

    private func finish(_ pair: VerificationTests.Pair) async throws {
        let (first, second) = try await VerificationTests.codes(pair)
        #expect(first == second)
        await pair.initiator.confirmCodesMatch()
        await pair.responder.confirmCodesMatch()
        try await Harness.waitUntil("completed") { pair.initiator.state == .completed && pair.responder.state == .completed }
        #expect(pair.initiator.verification.round == 1)
        #expect(try await pair.setup.keyStatus(of: pair.memberId, seenBy: pair.setup.owner) == .verified)
    }

    @Test func aLostRespondSendsTheSameNonceAgain() async throws {
        let pair = try await VerificationTests.pair("lost-respond", startInitiator: false)
        await pair.responder.accept()
        pair.setup.owner.api.dropNext("respondVerification")
        pair.initiator.start()
        try await finish(pair)
    }

    @Test func aLostAnswerToRespondGoesOn() async throws {
        let pair = try await VerificationTests.pair("lost-responded", startInitiator: false)
        await pair.responder.accept()
        pair.setup.owner.api.loseAnswer("respondVerification")
        pair.initiator.start()
        try await finish(pair)
    }

    @Test func aLostRevealSendsTheSameNonceAgain() async throws {
        let pair = try await VerificationTests.pair("lost-reveal")
        pair.member.api.dropNext("revealVerification")
        await pair.responder.accept()
        try await finish(pair)
    }

    @Test func aLostAnswerToRevealShowsTheCode() async throws {
        let pair = try await VerificationTests.pair("lost-revealed")
        pair.member.api.loseAnswer("revealVerification")
        await pair.responder.accept()
        try await finish(pair)
    }

    @Test func aLostAnswerToAcceptGoesOnWithTheSameCommitment() async throws {
        let pair = try await VerificationTests.pair("lost-accept")
        pair.member.api.loseAnswer("acceptVerification")
        await pair.responder.accept()
        try await finish(pair)
    }

    @Test func aLostAnswerToConfirmStillRemembersThePin() async throws {
        let pair = try await VerificationTests.pair("lost-confirm")
        await pair.responder.accept()
        _ = try await VerificationTests.codes(pair)
        pair.setup.owner.api.loseAnswer("confirmVerification")
        await pair.initiator.confirmCodesMatch()
        try await Harness.waitUntil("confirmed") { pair.initiator.state == .waitingForOtherConfirm }
        await pair.responder.confirmCodesMatch()
        try await Harness.waitUntil("completed") { pair.initiator.state == .completed }
        let remembered = try await pair.setup.owner.repo.rememberedPin(about: pair.memberId, vaultId: pair.setup.vaultId)
        #expect(remembered?.kind == Pin.Kind.verified.rawValue)
    }

    @Test func thePinIsRememberedAsSoonAsConfirmReturns() async throws {
        let pair = try await VerificationTests.pair("confirm-pin")
        await pair.responder.accept()
        _ = try await VerificationTests.codes(pair)
        await pair.initiator.confirmCodesMatch()
        let remembered = try await pair.setup.owner.repo.rememberedPin(about: pair.memberId, vaultId: pair.setup.vaultId)
        #expect(remembered?.kind == Pin.Kind.verified.rawValue)
    }

    @Test func theVerifiedPinGoesToThePersonComparedOrToNobody() async throws {
        let pair = try await VerificationTests.pair("other-person")
        let setup = pair.setup
        let (_, otherId) = try await setup.add("other-person-c@example.com")
        await pair.responder.accept()
        _ = try await VerificationTests.codes(pair)
        pair.initiator.stop()
        await setup.server.tamperVerification(pair.initiator.verification.id) { $0.responderId = otherId }
        await pair.initiator.confirmCodesMatch()
        #expect(pair.initiator.state == .failed(.verificationRoundChanged))
        #expect(await setup.pinKind(by: setup.ownerId, about: otherId) == .tofu)
        #expect(await setup.pinKind(by: setup.ownerId, about: pair.memberId) == .tofu)
    }

    @Test func anAnswerAboutAnotherVaultEndsTheFlow() async throws {
        let pair = try await VerificationTests.pair("other-vault", startInitiator: false)
        await pair.setup.server.tamperVerification(pair.initiator.verification.id) { $0.vaultId = VaultID.random().rawValue }
        await pair.initiator.step()
        #expect(pair.initiator.state == .failed(.verificationRoundChanged))
    }

    @Test func aVerificationWithoutThisUserIsRefused() async throws {
        let pair = try await VerificationTests.pair("not-me", startInitiator: false)
        var foreign = pair.initiator.verification
        foreign.initiatorId = pair.memberId
        foreign.responderId = VaultID.random().rawValue
        let flow = try await pair.setup.owner.repo.verificationFlow(for: foreign)
        #expect(flow.state == .failed(.malformedServerData("verification")))
    }
}
