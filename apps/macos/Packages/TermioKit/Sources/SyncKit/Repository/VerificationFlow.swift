import APIKit
import Foundation
import Observation
import TermioCore
import VaultCrypto

/// One optional security-code verification between two members of a shared vault
/// (`docs/E2E-vaults.md` §7, `docs/api-sharing.md` "Verifications"). The initiator plays the
/// E2E "owner" role (`nO`), the responder the "invitee" role (`nI`, commitment). Each side keeps
/// its own nonce in memory, ties every call to the round it read, and confirms only what the code on
/// the screen was computed from. "Codes match" stores a `verified` pin about the other party.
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
        /// "<name> is verified": this user compared the codes, here or on another device, and the pin
        /// proves it. The server alone cannot bring the flow here (§7.4).
        case completed
        /// `commitmentMismatch`, `verificationRoundChanged`, `securityKeyChanged`, …
        case failed(SyncError)
        /// Declined, cancelled or expired.
        case ended(APIVerificationStatus)
    }

    /// What this side used in the current round, never the server's copy of it.
    private struct Round {
        var number: Int
        var myNonce: Data
        /// The other party's key as this round uses it.
        var otherPublicKey: Data
        /// Initiator: the commitment as first received. Responder: its own commitment.
        var commitment: Data
        /// The other side's nonce the code was computed from.
        var otherNonce: Data?
        var code: String?
        var confirmed = false
    }

    /// The person and the vault this side chose, or the request the user accepted. The code, the
    /// commitment and the pin use these, never those of a later answer.
    private struct Agreement: Equatable {
        var id: String
        var vaultId: String
        var initiatorId: String
        var responderId: String

        init(_ verification: APIVerification) {
            id = verification.id
            vaultId = verification.vaultId
            initiatorId = verification.initiatorId
            responderId = verification.responderId
        }
    }

    public let role: Role
    public private(set) var state: State
    public private(set) var verification: APIVerification
    public var pollInterval: Duration = .seconds(2)

    public let otherName: String

    private let repository: SyncedVaultRepository
    private let context: AccountContext
    private let agreed: Agreement
    private var round: Round?
    /// The responder's round while the server's answer to its commitment is missing.
    private var accepting: Round?
    /// Sent with "Codes match": it counts as soon as the server is known to have it.
    private var verifiedPin: Data?
    /// Bumped by every user action, so a poll that was in flight meanwhile is discarded.
    private var epoch = 0
    private var actionInFlight = false
    private var task: Task<Void, Never>?
    private var wake: AsyncStream<Void>.Continuation?

    init(repository: SyncedVaultRepository, verification: APIVerification, context: AccountContext) {
        self.repository = repository
        self.verification = verification
        self.context = context
        let me = context.userId.string
        let role: Role = verification.initiatorId == me ? .initiator : .responder
        self.role = role
        agreed = Agreement(verification)
        otherName = role == .initiator ? verification.responderName : verification.initiatorName
        if verification.initiatorId == verification.responderId || (role == .responder && verification.responderId != me) {
            state = .failed(.malformedServerData("verification")) // Not between this user and someone else.
        } else if verification.status == .completed {
            state = .waitingForOther // The first poll finds out whether it is so.
        } else if !verification.status.isOpen {
            state = .ended(verification.status)
        } else {
            state = role == .initiator ? .waitingForOther : .incoming
        }
    }

    private var otherId: String { role == .initiator ? agreed.responderId : agreed.initiatorId }
    private var beginning: State { role == .initiator ? .waitingForOther : .incoming }
    /// This side confirmed, as the server tells it.
    private var hasConfirmed: Bool { role == .initiator ? verification.initiatorConfirmed : verification.responderConfirmed }

    // MARK: Driving

    /// Follows the verification: polls every ``pollInterval`` and on SSE `verification` events.
    /// The initiator responds on its own; the responder reveals on its own after ``accept()``.
    public func start() {
        guard task == nil, !isFinal else { return }
        let (events, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        wake = continuation
        let notifications = Task { [repository, id = agreed.id] in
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

    /// One poll: fetch, and do this side's next step.
    func step() async {
        guard !actionInFlight, !isFinal else { return }
        let started = epoch
        do {
            let current = try await repository.api.verification(id: agreed.id)
            guard started == epoch, !actionInFlight else { return }
            try follow(current)
            try await advance(current)
        } catch {
            guard started == epoch else { return }
            handle(error)
        }
    }

    /// Runs a user action with polling paused; polls in flight are discarded. A second action at the
    /// same time does nothing.
    private func action(_ body: () async -> Void) async {
        guard !actionInFlight else { return }
        epoch += 1
        actionInFlight = true
        await body()
        actionInFlight = false
        epoch += 1
    }

    /// Every answer goes through here: one about another vault or other people ends the flow.
    private func follow(_ answer: APIVerification) throws {
        guard Agreement(answer) == agreed else { throw SyncError.verificationRoundChanged }
        verification = answer
    }

    private func advance(_ current: APIVerification) async throws {
        if let round, round.number != current.round {
            self.round = nil
            verifiedPin = nil
        }
        _ = resumeAccepted()
        if verifiedPin != nil, hasConfirmed, round?.confirmed == false {
            try await rememberPin() // "Codes match" arrived, its answer did not.
            round?.confirmed = true
        }
        switch current.status {
        case .completed:
            try await completeIfCompared()
        case .declined, .cancelled, .expired:
            finish(.ended(current.status))
        case .pending:
            round = nil
            state = beginning
        case .accepted, .responded, .revealed:
            try await advanceRound(current)
        default:
            break
        }
    }

    /// A round in progress: this side's next step, or start over when its nonce is gone, because the
    /// app was restarted in the middle (§7.2).
    private func advanceRound(_ current: APIVerification) async throws {
        guard let round else {
            if current.status == .accepted, role == .initiator { return try await respond(current) }
            return try await restart()
        }
        switch (current.status, role) {
        case (.accepted, .initiator): try await respond(current)
        case (.responded, .responder): try await reveal(current)
        case (.revealed, .initiator): try await showInitiatorCode(current)
        case (.revealed, .responder):
            // Also when the answer to the reveal was lost: the code covers what the server has, or it
            // is not shown.
            guard let code = round.code else { return try await restart() }
            guard round.confirmed || covers(round, current) else { throw SyncError.verificationRoundChanged }
            state = .showCode(code)
        default: break
        }
        if self.round?.confirmed == true { state = .waitingForOtherConfirm }
    }

    private func finish(_ final: State) {
        state = final
        round = nil
        accepting = nil
        task?.cancel()
        task = nil
    }

    /// Never on the server's word: this user compared the codes here, or their own pin says that they did.
    private func completeIfCompared() async throws {
        let started = epoch
        let isCompared = if round?.confirmed == true { true } else {
            try await repository.isVerified(otherId, vaultId: agreed.vaultId)
        }
        guard started == epoch, !isFinal else { return }
        if isCompared { await complete() } else { finish(.failed(.verificationNotCompared)) }
    }

    private func complete() async {
        finish(.completed)
        await repository.membershipChanged()
    }

    private func handle(_ error: any Error) {
        switch error {
        case let error as SyncError:
            round = nil
            state = .failed(error)
        case is VaultCryptoError:
            round = nil
            state = .failed(.malformedServerData("verification"))
        case let error as APIError where error.code == .verificationExpired:
            finish(.ended(.expired))
        case let error as APIError where error.code == .verificationState || error.code == .commitmentMismatch:
            round = nil // the round moved under us: follow the server on the next step
            verifiedPin = nil
        default:
            break // offline or transient: the next poll retries
        }
    }

    private func restart() async throws {
        round = nil
        accepting = nil
        verifiedPin = nil
        try await follow(repository.api.restartVerification(id: agreed.id))
        state = beginning
    }

    // MARK: Initiator

    /// Step 3: checks the responder key against my pin (if any), keeps the key and the commitment
    /// as first received and sends a fresh `nO`. When the server did not get it, the same one goes
    /// out again: never two for one round.
    private func respond(_ current: APIVerification) async throws {
        let mine: Round
        if let round {
            mine = round
        } else {
            let responderKey = try Codec.bytes(current.responderPublicKey, "responder key")
            let commitment = try Codec.bytes(current.commitment, "commitment")
            try await repository.checkPinnedKey(responderKey, of: otherId, vaultId: agreed.vaultId)
            mine = Round(
                number: current.round, myNonce: SystemRandom().bytes(VaultCrypto.protocolNonceSize),
                otherPublicKey: responderKey, commitment: commitment
            )
            round = mine
        }
        try await follow(repository.api.respondVerification(id: agreed.id, round: mine.number, nonce: mine.myNonce.base64URLString))
        state = .waitingForOther
    }

    /// Step 5: verifies `nI` against the commitment before showing any code.
    private func showInitiatorCode(_ current: APIVerification) async throws {
        guard var round, round.code == nil else { return }
        let responderNonce = try Codec.bytes(current.responderNonce, "responder nonce")
        do {
            try Invitation.verifyCommitment(
                round.commitment, inviteId: Codec.objectId(agreed.id), vaultId: Codec.objectId(agreed.vaultId),
                inviteePublicKey: round.otherPublicKey, inviteeNonce: responderNonce
            )
        } catch is VaultCryptoError {
            try? await restart()
            throw SyncError.commitmentMismatch
        }
        round.otherNonce = responderNonce
        let code = try securityCode(of: round, otherNonce: responderNonce)
        round.code = code
        self.round = round
        state = .showCode(code)
    }

    /// Initiator: withdraws the verification.
    public func cancel() async {
        await action { await end(.cancelled) { try await repository.api.cancelVerification(id: agreed.id) } }
    }

    private func end(_ status: APIVerificationStatus, _ call: () async throws -> APIVerification) async {
        switch state {
        case .completed, .ended: return
        default: break
        }
        stop()
        // When it fails, the verification expires on its own.
        if let answer = try? await call() { try? follow(answer) }
        finish(.ended(status))
    }

    // MARK: Responder

    /// Step 2: checks the initiator key against my pin (if any) and commits to a fresh `nI`.
    public func accept() async {
        await action { await performAccept() }
    }

    private func performAccept() async {
        guard !isFinal else { return }
        do {
            try await follow(repository.api.verification(id: agreed.id))
            if !resumeAccepted() { try await sendCommitment() }
            state = .waitingForOther
            start()
        } catch {
            handle(error)
            if accepting != nil { start() } // It may have arrived: the polls tell.
        }
    }

    private func sendCommitment() async throws {
        guard verification.status == .pending else { throw SyncError.invalidState("verification is not pending") }
        let initiatorKey = try Codec.bytes(verification.initiatorPublicKey, "initiator key")
        try await repository.checkPinnedKey(initiatorKey, of: otherId, vaultId: agreed.vaultId)
        let mine: Round
        if let accepting, accepting.number == verification.round, accepting.otherPublicKey == initiatorKey {
            mine = accepting // Never two commitments for one round.
        } else {
            let nonce = SystemRandom().bytes(VaultCrypto.protocolNonceSize)
            mine = try Round(
                number: verification.round, myNonce: nonce, otherPublicKey: initiatorKey,
                commitment: Invitation.commitment(
                    inviteId: Codec.objectId(agreed.id), vaultId: Codec.objectId(agreed.vaultId),
                    inviteePublicKey: context.identityKey.publicKeyData, inviteeNonce: nonce
                )
            )
        }
        accepting = mine
        try await follow(repository.api.acceptVerification(id: agreed.id, commitment: mine.commitment.base64URLString))
        accepting = nil
        round = mine
        round?.number = verification.round
    }

    /// The server has the commitment whose answer was lost: goes on with its nonce.
    private func resumeAccepted() -> Bool {
        guard let accepting, verification.status != .pending, verification.round == accepting.number,
              verification.commitment == accepting.commitment.base64URLString else { return false }
        round = accepting
        self.accepting = nil
        return true
    }

    /// Step 4: reveals `nI` only after receiving `nO`, and accepts no second `nO` (§7.1). Also after
    /// a reveal that failed on the way: the same nonce again.
    private func reveal(_ current: APIVerification) async throws {
        guard var round else { return }
        if round.otherNonce == nil {
            let initiatorNonce = try Codec.bytes(current.initiatorNonce, "initiator nonce")
            round.code = try securityCode(of: round, otherNonce: initiatorNonce)
            round.otherNonce = initiatorNonce
            self.round = round
        }
        try await follow(repository.api.revealVerification(id: agreed.id, round: round.number, nonce: round.myNonce.base64URLString))
        if let code = round.code { state = .showCode(code) }
    }

    public func decline() async {
        await action { await end(.declined) { try await repository.api.declineVerification(id: agreed.id) } }
    }

    // MARK: Both

    /// "Codes match": fetches the verification again, stops with `verificationRoundChanged` when it
    /// is not exactly what the code covered, then confirms (✱) with a `verified` pin about the key
    /// of the person compared, as this round used it. The device remembers that pin.
    public func confirmCodesMatch() async {
        await action { await performConfirmCodesMatch() }
    }

    private func performConfirmCodesMatch() async {
        guard case .showCode = state, let round else { return }
        do {
            try await follow(repository.api.verification(id: agreed.id))
            if verifiedPin != nil, hasConfirmed, verification.round == round.number {
                // The answer to the first try was lost.
            } else if covers(round, verification) {
                let pin = try Pin.seal(
                    kind: .verified, accountKey: context.accountKey, vaultId: Codec.objectId(agreed.vaultId),
                    subjectUserId: Codec.objectId(otherId), subjectPublicKey: round.otherPublicKey
                )
                verifiedPin = pin
                try await follow(repository.api.confirmVerification(
                    id: agreed.id, round: round.number, pin: pin.base64URLString, proof: context.accountKey.ownerProof
                ))
            } else {
                throw SyncError.verificationRoundChanged
            }
            try await rememberPin()
            self.round?.confirmed = true
            if verification.status == .completed {
                await complete()
            } else {
                state = .waitingForOtherConfirm
                start()
            }
        } catch let error as APIError where error.code == .verificationState {
            handle(SyncError.verificationRoundChanged)
        } catch {
            handle(error)
        }
    }

    private func rememberPin() async throws {
        guard let pin = verifiedPin else { return }
        verifiedPin = nil
        try await repository.rememberVerifiedPin(pin, about: otherId, vaultId: agreed.vaultId)
    }

    /// "Codes don't match": starts a new round (someone may be intercepting the verification).
    public func codesDontMatch() async {
        await action {
            guard !isFinal else { return }
            do {
                try await restart()
                start()
            } catch {
                handle(error)
            }
        }
    }

    // MARK: Helpers

    /// The 6 digits: VaultCrypto formats "482 913"; the UI formats them itself.
    private func securityCode(of round: Round, otherNonce: Data) throws -> String {
        let mine = context.identityKey.publicKeyData
        return try Invitation.securityCode(
            inviteId: Codec.objectId(agreed.id), vaultId: Codec.objectId(agreed.vaultId),
            ownerPublicKey: role == .initiator ? mine : round.otherPublicKey,
            inviteePublicKey: role == .initiator ? round.otherPublicKey : mine,
            ownerNonce: role == .initiator ? round.myNonce : otherNonce,
            inviteeNonce: role == .initiator ? otherNonce : round.myNonce
        ).filter(\.isNumber)
    }

    /// The server's record is exactly what the code of `round` was computed from.
    private func covers(_ round: Round, _ current: APIVerification) -> Bool {
        guard let otherNonce = round.otherNonce else { return false }
        let mine = context.identityKey.publicKeyData
        let (nonces, keys) = role == .initiator
            ? ((round.myNonce, otherNonce), (mine, round.otherPublicKey))
            : ((otherNonce, round.myNonce), (round.otherPublicKey, mine))
        return current.status == .revealed && current.round == round.number
            && current.initiatorNonce == nonces.0.base64URLString && current.responderNonce == nonces.1.base64URLString
            && current.initiatorPublicKey == keys.0.base64URLString && current.responderPublicKey == keys.1.base64URLString
            && current.commitment == round.commitment.base64URLString
    }
}
