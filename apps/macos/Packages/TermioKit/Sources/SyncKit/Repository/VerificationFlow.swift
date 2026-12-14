import APIKit
import Foundation
import Observation
import TermioCore
import VaultCrypto

/// One optional security-code verification between two members of a shared vault
/// (`docs/E2E-vaults.md` §7, `docs/api-sharing.md` "Verifications"). The initiator plays the
/// E2E "owner" role (`nO`), the responder the "invitee" role (`nI`, commitment). Each side keeps
/// its own nonce in memory, binds every call to the round it read, re-fetches right before
/// confirming and stores a `verified` pin about the other party on "Codes match".
///
/// UI copy: "Compare this code with <name> over a call or in person. Only continue if it matches
/// exactly." "Codes don't match" restarts and explains that someone may be intercepting it.
@MainActor @Observable
public final class VerificationFlow {
    public enum Role: Sendable, Equatable { case initiator, responder }

    public enum State: Equatable, Sendable {
        /// Initiator: waiting for accept; either side: waiting for the other's step.
        case waitingForOther
        /// Responder before ``accept()``: "<name> wants to verify security codes with you in <vault>".
        case incoming
        /// The 6-digit code ("482913"; the UI shows "482 913") with "Codes match" / "Codes don't match".
        case showCode(String)
        /// This side confirmed; the other has not yet.
        case waitingForOtherConfirm
        /// Both confirmed: the pins are `verified`.
        case completed
        /// `commitmentMismatch`, `verificationRoundChanged`, `securityKeyChanged`, …
        case failed(SyncError)
        /// Declined, cancelled or expired.
        case ended(APIVerificationStatus)
    }

    /// What this side used for the current round (never the server's echo of its own nonce).
    private struct Round {
        var number: Int
        var myNonce: Data
        /// The other party's key as this round used it.
        var otherPublicKey: Data
        /// Initiator: the commitment as first received. Responder: its own commitment.
        var commitment: Data
        /// The other side's nonce the code was computed from.
        var otherNonce: Data?
        var code: String?
        var confirmed = false
    }

    public let role: Role
    public private(set) var state: State
    public private(set) var verification: APIVerification
    public var pollInterval: Duration = .seconds(2)

    public var otherName: String { role == .initiator ? verification.responderName : verification.initiatorName }

    private let repository: SyncedVaultRepository
    private let context: AccountContext
    private var round: Round?
    /// Bumped by every user action, so a poll that was in flight meanwhile is discarded.
    private var epoch = 0
    private var actionInFlight = false
    private var task: Task<Void, Never>?
    private var wake: AsyncStream<Void>.Continuation?

    init(repository: SyncedVaultRepository, verification: APIVerification, context: AccountContext) {
        self.repository = repository
        self.verification = verification
        self.context = context
        role = verification.initiatorId == context.userId.string ? .initiator : .responder
        state = role == .initiator ? .waitingForOther : .incoming
        if !verification.status.isOpen && verification.status != .completed { state = .ended(verification.status) }
        if verification.status == .completed { state = .completed }
    }

    private var otherId: String { role == .initiator ? verification.responderId : verification.initiatorId }

    // MARK: Driving

    /// Follows the verification: polls every ``pollInterval`` and on SSE `verification` events.
    /// The initiator responds on its own; the responder reveals on its own after ``accept()``.
    public func start() {
        guard task == nil else { return }
        let (events, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        wake = continuation
        let notifications = Task { [repository, id = verification.id] in
            for await note in await repository.notifications() {
                if case let .verification(eventId, _, _, _) = note, eventId == id { continuation.yield() }
            }
        }
        task = Task { [weak self] in
            defer { notifications.cancel() }
            while let self, !Task.isCancelled {
                await self.step()
                if self.isFinal {
                    self.task = nil
                    return
                }
                let interval = self.pollInterval
                let sleeper = Task {
                    try? await Task.sleep(for: interval)
                    continuation.yield()
                }
                var iterator = events.makeAsyncIterator()
                _ = await iterator.next()
                sleeper.cancel()
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
        wake?.finish()
        wake = nil
    }

    private var isFinal: Bool {
        switch state {
        case .completed, .ended, .failed: true
        default: false
        }
    }

    /// One poll: fetch and advance.
    func step() async {
        guard !actionInFlight else { return }
        let started = epoch
        do {
            let current = try await repository.api.verification(id: verification.id)
            guard started == epoch, !actionInFlight else { return }
            try await advance(current)
        } catch {
            guard started == epoch else { return }
            handle(error)
        }
    }

    /// Runs a user action with polling paused; polls in flight are discarded.
    private func action(_ body: () async -> Void) async {
        epoch += 1
        actionInFlight = true
        await body()
        actionInFlight = false
        epoch += 1
    }

    private func advance(_ current: APIVerification) async throws {
        verification = current
        if let round, round.number != current.round { self.round = nil }
        switch current.status {
        case .completed:
            finish(.completed)
            await repository.membershipChanged()
        case .declined, .cancelled, .expired:
            finish(.ended(current.status))
        case .pending:
            round = nil
            if case .failed = state { return }
            state = role == .initiator ? .waitingForOther : .incoming
        case .accepted, .responded, .revealed:
            try await advanceRound(current)
        default:
            break
        }
    }

    /// A round in progress: this side's next step, or start over when its nonce is gone.
    private func advanceRound(_ current: APIVerification) async throws {
        switch (current.status, role) {
        case (.accepted, .initiator): try await respond(current)
        case (.responded, .responder): try await reveal(current)
        case (.revealed, .initiator): try await showInitiatorCode(current)
        case (.revealed, .responder): if round?.code == nil { try await restartLostRound() }
        default: if round == nil { try await restartLostRound() }
        }
        if let round, round.confirmed { state = .waitingForOtherConfirm }
    }

    private func finish(_ final: State) {
        state = final
        round = nil
        task?.cancel()
        task = nil
    }

    private func handle(_ error: any Error) {
        switch error {
        case let error as SyncError:
            state = .failed(error)
        case let error as APIError where error.code == .verificationExpired:
            finish(.ended(.expired))
        case let error as APIError where error.code == .verificationState || error.code == .commitmentMismatch:
            round = nil // the round moved under us: follow the server on the next step
        default:
            break // offline or transient: the next poll retries
        }
    }

    /// A round in progress whose nonce this app no longer has (restarted): start over (§7.2).
    private func restartLostRound() async throws {
        round = nil
        verification = try await repository.api.restartVerification(id: verification.id)
        state = role == .initiator ? .waitingForOther : .incoming
    }

    // MARK: Initiator

    /// Step 3: checks the responder key against my pin (if any), keeps the commitment as first
    /// received and sends a fresh `nO` for this round.
    private func respond(_ current: APIVerification) async throws {
        guard round == nil else { return }
        let responderKey = try Codec.bytes(current.responderPublicKey, "responder key")
        try await checkAgainstPin(responderKey)
        let nonce = SystemRandom().bytes(VaultCrypto.protocolNonceSize)
        round = try Round(
            number: current.round, myNonce: nonce, otherPublicKey: responderKey,
            commitment: Codec.bytes(current.commitment, "commitment")
        )
        verification = try await repository.api.respondVerification(id: current.id, round: current.round, nonce: nonce.base64URLString)
        state = .waitingForOther
    }

    /// Step 5: verifies `nI` against the commitment before showing any code.
    private func showInitiatorCode(_ current: APIVerification) async throws {
        guard var round else { return try await restartLostRound() }
        if round.code != nil { return }
        let responderNonce = try Codec.bytes(current.responderNonce, "responder nonce")
        let ids = try ids(current)
        do {
            try Invitation.verifyCommitment(
                round.commitment, inviteId: ids.verification, vaultId: ids.vault, inviteePublicKey: round.otherPublicKey,
                inviteeNonce: responderNonce
            )
        } catch {
            self.round = nil
            _ = try? await repository.api.restartVerification(id: current.id)
            throw SyncError.commitmentMismatch
        }
        let code = try Invitation.securityCode(
            inviteId: ids.verification, vaultId: ids.vault, ownerPublicKey: context.identityKey.publicKeyData,
            inviteePublicKey: round.otherPublicKey, ownerNonce: round.myNonce, inviteeNonce: responderNonce
        ).filter(\.isNumber)
        round.otherNonce = responderNonce
        round.code = code
        self.round = round
        state = .showCode(code)
    }

    /// Initiator: withdraws the verification.
    public func cancel() async {
        await action { await performCancel() }
    }

    private func performCancel() async {
        stop()
        verification = (try? await repository.api.cancelVerification(id: verification.id)) ?? verification
        state = .ended(.cancelled)
    }

    // MARK: Responder

    /// Step 2: checks the initiator key against my pin (if any) and commits to a fresh `nI`.
    public func accept() async {
        await action { await performAccept() }
    }

    private func performAccept() async {
        do {
            let current = try await repository.api.verification(id: verification.id)
            verification = current
            guard current.status == .pending else { throw SyncError.invalidState("verification is not pending") }
            let initiatorKey = try Codec.bytes(current.initiatorPublicKey, "initiator key")
            try await checkAgainstPin(initiatorKey)
            let ids = try ids(current)
            let nonce = SystemRandom().bytes(VaultCrypto.protocolNonceSize)
            let commitment = try Invitation.commitment(
                inviteId: ids.verification, vaultId: ids.vault, inviteePublicKey: context.identityKey.publicKeyData,
                inviteeNonce: nonce
            )
            let accepted = try await repository.api.acceptVerification(id: current.id, commitment: commitment.base64URLString)
            round = Round(number: accepted.round, myNonce: nonce, otherPublicKey: initiatorKey, commitment: commitment)
            verification = accepted
            state = .waitingForOther
            start()
        } catch {
            handle(error)
            if case .failed = state { return }
            state = .incoming
        }
    }

    /// Step 4: reveals `nI` only after receiving `nO`, and accepts no second `nO` (§7.1).
    private func reveal(_ current: APIVerification) async throws {
        guard var round else { return try await restartLostRound() }
        if round.otherNonce != nil { return }
        let initiatorNonce = try Codec.bytes(current.initiatorNonce, "initiator nonce")
        let ids = try ids(current)
        let code = try Invitation.securityCode(
            inviteId: ids.verification, vaultId: ids.vault, ownerPublicKey: round.otherPublicKey,
            inviteePublicKey: context.identityKey.publicKeyData, ownerNonce: initiatorNonce, inviteeNonce: round.myNonce
        ).filter(\.isNumber) // VaultCrypto formats "482 913"; the UI formats the 6 digits itself
        round.otherNonce = initiatorNonce
        round.code = code
        self.round = round
        verification = try await repository.api.revealVerification(id: current.id, round: current.round, nonce: round.myNonce.base64URLString)
        state = .showCode(code)
    }

    public func decline() async {
        await action { await performDecline() }
    }

    private func performDecline() async {
        stop()
        verification = (try? await repository.api.declineVerification(id: verification.id)) ?? verification
        state = .ended(.declined)
    }

    // MARK: Both

    /// "Codes match": re-fetches the verification, aborts with `verificationRoundChanged` if the
    /// round or nonces differ from what the code was computed from, then confirms (✱) with a
    /// `verified` pin about the other party's key as this round used it.
    public func confirmCodesMatch() async {
        await action { await performConfirmCodesMatch() }
    }

    private func performConfirmCodesMatch() async {
        guard case .showCode = state, let round, let otherNonce = round.otherNonce else { return }
        do {
            let current = try await repository.api.verification(id: verification.id)
            verification = current
            let (initiatorNonce, responderNonce) = role == .initiator ? (round.myNonce, otherNonce) : (otherNonce, round.myNonce)
            let responderKey = role == .initiator ? round.otherPublicKey : context.identityKey.publicKeyData
            guard current.status == .revealed, current.round == round.number,
                  current.initiatorNonce == initiatorNonce.base64URLString,
                  current.responderNonce == responderNonce.base64URLString,
                  current.responderPublicKey == responderKey.base64URLString,
                  role == .responder || current.commitment == round.commitment.base64URLString
            else {
                self.round = nil
                throw SyncError.verificationRoundChanged
            }
            let ids = try ids(current)
            let pin = try Pin.seal(
                kind: .verified, accountKey: context.accountKey, vaultId: ids.vault,
                subjectUserId: Codec.objectId(otherId), subjectPublicKey: round.otherPublicKey
            )
            let confirmed = try await repository.api.confirmVerification(
                id: current.id, round: current.round, pin: pin.base64URLString, proof: context.accountKey.ownerProof
            )
            self.round?.confirmed = true
            verification = confirmed
            if confirmed.status == .completed {
                finish(.completed)
                await repository.membershipChanged()
            } else {
                state = .waitingForOtherConfirm
                start()
            }
        } catch let error as APIError where error.code == .verificationState {
            self.round = nil
            state = .failed(.verificationRoundChanged)
        } catch {
            handle(error)
        }
    }

    /// "Codes don't match": starts a new round (someone may be intercepting the verification).
    public func codesDontMatch() async {
        await action { await performCodesDontMatch() }
    }

    private func performCodesDontMatch() async {
        round = nil
        verification = (try? await repository.api.restartVerification(id: verification.id)) ?? verification
        state = role == .initiator ? .waitingForOther : .incoming
        if role == .initiator { start() }
    }

    // MARK: Helpers

    private func ids(_ current: APIVerification) throws -> (verification: ObjectId, vault: ObjectId) {
        try (Codec.objectId(current.id), Codec.objectId(current.vaultId))
    }

    /// §7.1: the other party's key in the verification must equal my pin about them, if I hold one.
    private func checkAgainstPin(_ otherKey: Data) async throws {
        guard let pinned = try await repository.pinnedPublicKey(of: otherId, vaultId: verification.vaultId) else { return }
        guard Pin.status(pinnedPublicKey: pinned, publishedPublicKey: otherKey) == .matches else {
            throw SyncError.securityKeyChanged(userId: otherId)
        }
    }
}
