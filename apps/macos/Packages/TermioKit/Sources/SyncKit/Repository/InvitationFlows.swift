import APIKit
import Foundation
import Observation
import TermioCore
import VaultCrypto

/// The vault owner's side of one invitation (`docs/E2E.md` §7). States the UI renders:
/// `waitingForInvitee` ("Waiting for <email> to accept") → `waitingForReveal` → `showCode(code)`:
/// "Compare this code with <name> over a call or in person. Only continue if it matches exactly."
/// with "Codes match" (``confirmCodesMatch()``) and "Codes don't match" (``codesDontMatch()``,
/// explains that someone may be intercepting the invitation) → `completed`. `closed` when the
/// invitation was declined, cancelled or expired.
@MainActor @Observable
public final class OwnerInvitationFlow {
    public enum State: Equatable, Sendable {
        case waitingForInvitee
        case waitingForReveal
        case showCode(String)
        case granting
        case completed
        case closed(APIInvitationStatus)
        case failed(SyncError)
    }

    public private(set) var state: State = .waitingForInvitee
    public private(set) var invitation: APIInvitation
    public var pollInterval: Duration = .seconds(2)
    private let repository: SyncedVaultRepository
    private var round: InvitationOwner?
    private var task: Task<Void, Never>?

    init(repository: SyncedVaultRepository, invitation: APIInvitation) {
        self.repository = repository
        self.invitation = invitation
    }

    /// Follows the invitation (polling; SSE `invite` events only make it faster).
    public func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.step()
                if case .completed = self.state { return }
                if case .closed = self.state { return }
                try? await Task.sleep(for: self.pollInterval)
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    func step() async {
        do {
            let api = repository.api
            invitation = try await api.invite(id: invitation.id)
            switch invitation.status {
            case .pending:
                round = nil
                if case .granting = state { return }
                state = .waitingForInvitee
            case .accepted where round == nil:
                let context = await repository.invitationContext()
                let owner = try InvitationOwner(
                    inviteId: Codec.objectId(invitation.id), vaultId: Codec.objectId(invitation.vaultId),
                    inviteeId: Codec.objectId(invitation.inviteeId ?? ""),
                    inviteePublicKey: Codec.bytes(invitation.inviteePublicKey, "invitee key"),
                    commitment: Codec.bytes(invitation.commitment, "commitment"), identityKey: context.identityKey
                )
                round = owner
                invitation = try await api.respondInvite(id: invitation.id, nonce: owner.ownerNonce.base64URLString)
                state = .waitingForReveal
            case .revealed:
                guard let round, case .waitingForReveal = state else { return }
                do {
                    let code = try round.receiveInviteeNonce(Codec.bytes(invitation.inviteeNonce, "invitee nonce"))
                    state = .showCode(code)
                } catch {
                    _ = try? await api.restartInvite(id: invitation.id)
                    self.round = nil
                    state = .failed(.commitmentMismatch)
                }
            case .completed:
                state = .completed
            case .declined, .cancelled, .expired:
                state = .closed(invitation.status)
            default:
                break
            }
        } catch let error as SyncError {
            state = .failed(error)
        } catch let error as APIError where error.code == .inviteState {
            round = nil // the round restarted under us: follow the server
        } catch {
            // Offline or transient: the next poll retries.
        }
    }

    /// "Codes match": re-fetches the invitation, checks it is still the round whose code was
    /// compared (same invitee key, commitment and nonces), then grants (✱).
    public func confirmCodesMatch() async {
        guard case .showCode = state, let round else { return }
        state = .granting
        do {
            let api = repository.api
            let current = try await api.invite(id: invitation.id)
            guard current.status == .revealed,
                  current.commitment == round.commitment.base64URLString,
                  current.inviteePublicKey == round.inviteePublicKey.base64URLString,
                  current.ownerNonce == round.ownerNonce.base64URLString,
                  current.inviteeNonce == invitation.inviteeNonce
            else { throw SyncError.invitationRoundChanged }
            guard let vault = VaultID(invitation.vaultId) else { throw SyncError.malformedServerData("vault id") }
            let context = await repository.invitationContext()
            let vaultKey = try await repository.currentVaultKey(vault)
            let (grant, pin) = try round.complete(vaultKey: vaultKey, ownerId: context.userId, accountKey: context.accountKey)
            _ = try await api.grantMember(
                vaultId: invitation.vaultId, userId: current.inviteeId ?? "",
                APIGrantMemberRequest(inviteId: invitation.id, grant: Codec.apiGrant(grant), memberPin: pin.base64URLString),
                proof: context.accountKey.ownerProof
            )
            state = .completed
            stop()
            await repository.membershipChanged()
        } catch let error as SyncError {
            state = .failed(error)
        } catch let error as APIError where error.code == .inviteState {
            state = .failed(.invitationRoundChanged)
        } catch {
            state = .failed(.invalidState(String(describing: type(of: error))))
        }
    }

    /// "Codes don't match": starts a new round (someone may be intercepting the invitation).
    public func codesDontMatch() async {
        round = nil
        invitation = (try? await repository.api.restartInvite(id: invitation.id)) ?? invitation
        state = .waitingForInvitee
    }

    public func cancelInvitation() async {
        stop()
        invitation = (try? await repository.api.cancelInvite(id: invitation.id)) ?? invitation
        state = .closed(.cancelled)
    }
}

/// The invitee's side (§7): `invited` ("<inviter> invited you to <vault>": Accept / Decline) →
/// ``accept()`` → `waitingForOwner` → `showCode(code)` with "Codes match" / "Codes don't match" →
/// `waitingForOwnerGrant` (until the owner confirmed too) → `completed` (pin stored; the vault
/// syncs). After a restart by either side the flow goes back to `invited`.
@MainActor @Observable
public final class InviteeInvitationFlow {
    public enum State: Equatable, Sendable {
        case invited
        case waitingForOwner
        case showCode(String)
        case waitingForOwnerGrant
        case completed
        case closed(APIInvitationStatus)
        case failed(SyncError)
    }

    public private(set) var state: State = .invited
    public private(set) var invitation: APIInvitation
    public var pollInterval: Duration = .seconds(2)
    private let repository: SyncedVaultRepository
    private var round: InvitationInvitee?
    private var confirmedPin: Data?
    private var task: Task<Void, Never>?

    init(repository: SyncedVaultRepository, invitation: APIInvitation) {
        self.repository = repository
        self.invitation = invitation
    }

    /// Step 2: commits to a fresh nonce and accepts, then follows the round.
    public func accept() async {
        do {
            let context = await repository.invitationContext()
            let invitee = try InvitationInvitee(
                inviteId: Codec.objectId(invitation.id), vaultId: Codec.objectId(invitation.vaultId),
                ownerId: Codec.objectId(invitation.inviterId), ownerPublicKey: Codec.bytes(invitation.ownerPublicKey, "owner key"),
                identityKey: context.identityKey
            )
            round = invitee
            confirmedPin = nil
            invitation = try await repository.api.acceptInvite(id: invitation.id, commitment: invitee.commitment.base64URLString)
            state = .waitingForOwner
            startPolling()
        } catch let error as SyncError {
            state = .failed(error)
        } catch {
            state = .failed(.invalidState(String(describing: type(of: error))))
        }
    }

    private func startPolling() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.step()
                switch self.state {
                case .completed, .closed, .invited, .failed: self.task = nil
                    return
                default: break
                }
                try? await Task.sleep(for: self.pollInterval)
            }
        }
    }

    func step() async {
        do {
            let api = repository.api
            invitation = try await api.invite(id: invitation.id)
            switch invitation.status {
            case .pending:
                round = nil
                state = .invited
            case .responded:
                guard let round, case .waitingForOwner = state else { return }
                // Reveal only after seeing nO, and accept no second nO (§7.1).
                let (nonce, code) = try round.receiveOwnerNonce(Codec.bytes(invitation.ownerNonce, "owner nonce"))
                invitation = try await api.revealInvite(id: invitation.id, nonce: nonce.base64URLString)
                state = .showCode(code)
            case .completed:
                if confirmedPin != nil { try await storePin() }
            case .declined, .cancelled, .expired:
                state = .closed(invitation.status)
            default:
                break
            }
        } catch let error as SyncError {
            state = .failed(error)
        } catch let error as APIError where error.code == .commitmentMismatch || error.code == .inviteState {
            round = nil
            state = .invited
        } catch {
            // Offline or transient: the next poll retries.
        }
    }

    /// "Codes match": pins the owner key this round covered; stored once the owner granted.
    public func confirmCodesMatch() async {
        guard case .showCode = state, let round else { return }
        do {
            let context = await repository.invitationContext()
            confirmedPin = try round.confirmOwnerPin(accountKey: context.accountKey)
            state = .waitingForOwnerGrant
            if invitation.status == .completed { try await storePin() } else { startPolling() }
        } catch let error as SyncError {
            state = .failed(error)
        } catch {
            state = .failed(.invalidState(String(describing: type(of: error))))
        }
    }

    private func storePin() async throws {
        guard let confirmedPin else { return }
        let context = await repository.invitationContext()
        _ = try await repository.api.putOwnerPin(
            vaultId: invitation.vaultId, ownerPin: confirmedPin.base64URLString, proof: context.accountKey.ownerProof
        )
        self.confirmedPin = nil
        state = .completed
        await repository.membershipChanged()
    }

    /// "Codes don't match": restarts the round (someone may be intercepting the invitation).
    public func codesDontMatch() async {
        round = nil
        confirmedPin = nil
        task?.cancel()
        task = nil
        invitation = (try? await repository.api.restartInvite(id: invitation.id)) ?? invitation
        state = .invited
    }

    public func decline() async {
        task?.cancel()
        task = nil
        invitation = (try? await repository.api.declineInvite(id: invitation.id)) ?? invitation
        state = .closed(.declined)
    }
}
