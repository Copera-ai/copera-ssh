import APIKit
import Foundation
import VaultCrypto

// Verifications (`docs/api-sharing.md` "Verifications", `docs/E2E-vaults.md` §7).
extension FakeServer {
    func storeVerification(_ verification: APIVerification) {
        if verifications[verification.id] == nil { verificationOrder.append(verification.id) }
        verifications[verification.id] = verification
        hub.send(
            .verification(id: verification.id, vaultId: verification.vaultId, status: verification.status, round: verification.round),
            to: [verification.initiatorId, verification.responderId]
        )
    }

    private func partyVerification(_ caller: Caller, _ id: String) throws -> APIVerification {
        guard let verification = verifications[id],
              caller.userId == verification.initiatorId || caller.userId == verification.responderId
        else { throw Self.fail(400, .notFound) }
        return verification
    }

    /// Clears the round and increments it, back to `pending`.
    static func resetRound(_ verification: inout APIVerification) {
        verification.status = .pending
        verification.round += 1
        verification.commitment = nil
        verification.initiatorNonce = nil
        verification.responderNonce = nil
        verification.responderPublicKey = nil
        verification.initiatorConfirmed = false
        verification.responderConfirmed = false
        verification.roundExpiresAt = nil
    }

    /// A state call: the right party, an open verification, the expected state and round.
    private func step(
        _ caller: Caller, _ id: String, party: KeyPath<APIVerification, String>?, from states: Set<APIVerificationStatus>, round: Int?
    ) throws -> APIVerification {
        let verification = try partyVerification(caller, id)
        if let party, verification[keyPath: party] != caller.userId { throw Self.fail(403, .forbidden) }
        if verification.status == .expired { throw Self.fail(409, .verificationExpired) }
        guard states.contains(verification.status), round.map({ $0 == verification.round }) ?? true else {
            throw Self.fail(409, .verificationState)
        }
        return verification
    }

    func createVerification(_ caller: Caller, vaultId: String, userId: String) throws -> APIVerification {
        let vault = try memberVault(vaultId, caller)
        guard vault.kind == .shared else { throw Self.fail(400, .personalVault) }
        guard userId != caller.userId, vault.member(userId) != nil else { throw Self.fail(400, .notFound) }
        guard let initiatorKey = users[caller.userId]?.bundle?.identityPublicKey, users[userId]?.bundle != nil else {
            throw Self.fail(409, .keysNotSetUp)
        }
        let parties = Set([caller.userId, userId])
        if let open = verifications.values.first(where: {
            $0.vaultId == vaultId && $0.status.isOpen && Set([$0.initiatorId, $0.responderId]) == parties
        }) {
            throw Self.fail(409, .verificationOpen, verificationId: open.id)
        }
        let verification = APIVerification(
            id: newId(), vaultId: vaultId, vaultName: vault.name, initiatorId: caller.userId,
            initiatorName: users[caller.userId]?.name ?? "", responderId: userId, responderName: users[userId]?.name ?? "",
            initiatorPublicKey: initiatorKey, status: .pending, createdAt: Self.date, expiresAt: Self.date
        )
        storeVerification(verification)
        return verification
    }

    func listVerifications(_ caller: Caller) -> APIVerifications {
        let all = verificationOrder.reversed().compactMap { verifications[$0] }
        return APIVerifications(
            incoming: all.filter { $0.responderId == caller.userId }, outgoing: all.filter { $0.initiatorId == caller.userId }
        )
    }

    func verification(_ caller: Caller, id: String) throws -> APIVerification { try partyVerification(caller, id) }

    func acceptVerification(_ caller: Caller, id: String, commitment: String) throws -> APIVerification {
        var verification = try step(caller, id, party: \.responderId, from: [.pending], round: nil)
        _ = try Self.bytes(commitment, count: 32)
        verification.responderPublicKey = users[caller.userId]?.bundle?.identityPublicKey
        verification.commitment = commitment
        verification.status = .accepted
        verification.roundExpiresAt = Self.date
        storeVerification(verification)
        return verification
    }

    func respondVerification(_ caller: Caller, id: String, round: Int, nonce: String) throws -> APIVerification {
        var verification = try step(caller, id, party: \.initiatorId, from: [.accepted], round: round)
        _ = try Self.bytes(nonce, count: 32)
        verification.initiatorNonce = nonce
        verification.status = .responded
        storeVerification(verification)
        return verification
    }

    /// Checks `SHA-256("termio/v1/invite-commit" ‖ id ‖ vaultId ‖ responderPub ‖ nonce)`; a
    /// mismatch resets the round.
    func revealVerification(_ caller: Caller, id: String, round: Int, nonce: String) throws -> APIVerification {
        var verification = try step(caller, id, party: \.responderId, from: [.responded], round: round)
        let expected = try Self.hash(
            label: "invite-commit", Self.hexBytes(verification.id), Self.hexBytes(verification.vaultId),
            Self.bytes(verification.responderPublicKey, count: 65), Self.bytes(nonce, count: 32)
        )
        guard expected.base64URLString == verification.commitment else {
            Self.resetRound(&verification)
            storeVerification(verification)
            throw Self.fail(400, .commitmentMismatch)
        }
        verification.responderNonce = nonce
        verification.status = .revealed
        storeVerification(verification)
        return verification
    }

    /// Stores the caller's `verified` pin about the other party; both confirmed → `completed`.
    func confirmVerification(_ caller: Caller, id: String, round: Int, pin: String, proof: Data) throws -> APIVerification {
        var verification = try step(caller, id, party: nil, from: [.revealed], round: round)
        try requireProof(caller, proof)
        let initiator = caller.userId == verification.initiatorId
        let other = initiator ? verification.responderId : verification.initiatorId
        _ = try putPin(caller, vaultId: verification.vaultId, subjectId: other, kind: .verified, pin: pin, proof: proof)
        if initiator { verification.initiatorConfirmed = true } else { verification.responderConfirmed = true }
        if verification.initiatorConfirmed && verification.responderConfirmed { verification.status = .completed }
        storeVerification(verification)
        return verification
    }

    func restartVerification(_ caller: Caller, id: String) throws -> APIVerification {
        var verification = try step(caller, id, party: nil, from: [.pending, .accepted, .responded, .revealed], round: nil)
        Self.resetRound(&verification)
        storeVerification(verification)
        return verification
    }

    func closeVerification(_ caller: Caller, id: String, as status: APIVerificationStatus) throws -> APIVerification {
        let party: KeyPath<APIVerification, String> = status == .declined ? \.responderId : \.initiatorId
        var verification = try step(caller, id, party: party, from: [.pending, .accepted, .responded, .revealed], round: nil)
        verification.status = status
        storeVerification(verification)
        return verification
    }

    /// Test hook: rewrites a verification as a lying server would (no event).
    func tamperVerification(_ id: String, _ change: @Sendable (inout APIVerification) -> Void) {
        guard var verification = verifications[id] else { return }
        change(&verification)
        verifications[id] = verification
    }

    func verificationState(_ id: String) -> APIVerification? { verifications[id] }
}
