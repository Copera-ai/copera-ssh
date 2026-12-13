import CryptoKit
import Foundation
import Synchronization

/// Commit-then-reveal invitation exchange and security code (docs/E2E.md §7).
public enum Invitation {
    /// `SHA-256(L("invite-commit") ‖ inviteId ‖ vaultId ‖ IK_i_pub ‖ nI)`.
    public static func commitment(inviteId: ObjectId, vaultId: ObjectId, inviteePublicKey: Data, inviteeNonce: Data) throws -> Data {
        try Primitives.hash(
            .inviteCommit, inviteId.bytes, vaultId.bytes,
            P256Codec.validatedPublicKey(inviteePublicKey),
            Primitives.expectLength(inviteeNonce, VaultCrypto.protocolNonceSize, "invitee nonce")
        )
    }

    public static func verifyCommitment(
        _ commitment: Data, inviteId: ObjectId, vaultId: ObjectId, inviteePublicKey: Data, inviteeNonce: Data
    ) throws {
        let expected = try self.commitment(inviteId: inviteId, vaultId: vaultId, inviteePublicKey: inviteePublicKey, inviteeNonce: inviteeNonce)
        guard Primitives.constantTimeEqual(expected, commitment) else { throw VaultCryptoError.commitment }
    }

    /// `SHA-256(L("member-code") ‖ inviteId ‖ vaultId ‖ IK_o_pub ‖ IK_i_pub ‖ nO ‖ nI)`.
    static func codeDigest( // swiftlint:disable:this function_parameter_count
        inviteId: ObjectId, vaultId: ObjectId, ownerPublicKey: Data, inviteePublicKey: Data, ownerNonce: Data, inviteeNonce: Data
    ) throws -> Data {
        try Primitives.hash(
            .memberCode, inviteId.bytes, vaultId.bytes,
            P256Codec.validatedPublicKey(ownerPublicKey),
            P256Codec.validatedPublicKey(inviteePublicKey),
            Primitives.expectLength(ownerNonce, VaultCrypto.protocolNonceSize, "owner nonce"),
            Primitives.expectLength(inviteeNonce, VaultCrypto.protocolNonceSize, "invitee nonce")
        )
    }

    /// The 6-digit security code, shown as `"482 913"`.
    public static func securityCode( // swiftlint:disable:this function_parameter_count
        inviteId: ObjectId, vaultId: ObjectId, ownerPublicKey: Data, inviteePublicKey: Data, ownerNonce: Data, inviteeNonce: Data
    ) throws -> String {
        try Primitives.sixDigitCode(codeDigest(
            inviteId: inviteId, vaultId: vaultId, ownerPublicKey: ownerPublicKey,
            inviteePublicKey: inviteePublicKey, ownerNonce: ownerNonce, inviteeNonce: inviteeNonce
        ))
    }
}

/// The invitee side of one round (§7, steps 2, 4, 5, 7). Keeps `nI` and the owner key from the
/// invitation locally; accepts exactly one `nO`. "Start over" = a new instance.
public final class InvitationInvitee: Sendable {
    private enum State {
        case accepted
        case revealed(code: String)
        case pinned
    }

    public let inviteId: ObjectId
    public let vaultId: ObjectId
    public let ownerId: ObjectId
    /// `IK_o_pub` from the invitation (this round's snapshot).
    public let ownerPublicKey: Data
    public let identityKey: IdentityKey
    private let nonce: Data
    /// `commitment` for `POST /invites/:id/accept`.
    public let commitment: Data
    private let state = Mutex(State.accepted)

    public convenience init(inviteId: ObjectId, vaultId: ObjectId, ownerId: ObjectId, ownerPublicKey: Data, identityKey: IdentityKey) throws {
        try self.init(
            inviteId: inviteId, vaultId: vaultId, ownerId: ownerId, ownerPublicKey: ownerPublicKey,
            identityKey: identityKey, random: SystemRandom()
        )
    }

    init(
        inviteId: ObjectId, vaultId: ObjectId, ownerId: ObjectId, ownerPublicKey: Data, identityKey: IdentityKey, random: some RandomSource
    ) throws {
        self.inviteId = inviteId
        self.vaultId = vaultId
        self.ownerId = ownerId
        self.ownerPublicKey = try P256Codec.validatedPublicKey(ownerPublicKey)
        self.identityKey = identityKey
        nonce = random.bytes(VaultCrypto.protocolNonceSize)
        commitment = try Invitation.commitment(
            inviteId: inviteId, vaultId: vaultId, inviteePublicKey: identityKey.publicKeyData, inviteeNonce: nonce
        )
    }

    /// Step 4, after seeing `nO`: returns `nI` to reveal and the code to show. A second `nO`
    /// is refused.
    public func receiveOwnerNonce(_ ownerNonce: Data) throws -> (reveal: Data, code: String) {
        let code = try Invitation.securityCode(
            inviteId: inviteId, vaultId: vaultId, ownerPublicKey: ownerPublicKey,
            inviteePublicKey: identityKey.publicKeyData, ownerNonce: ownerNonce, inviteeNonce: nonce
        )
        try state.withLock { state in
            guard case .accepted = state else { throw VaultCryptoError.invalidInput("owner nonce already received") }
            state = .revealed(code: code)
        }
        return (nonce, code)
    }

    /// Step 7, after "Codes match": `ownerPin` for `PUT /vaults/:id/members/me/pin` ✱, pinning
    /// the owner key this round's code covered.
    public func confirmOwnerPin(accountKey: AccountKey) throws -> Data {
        try confirmOwnerPin(accountKey: accountKey, nonce: AES.GCM.Nonce())
    }

    func confirmOwnerPin(accountKey: AccountKey, nonce: AES.GCM.Nonce) throws -> Data {
        try state.withLock { state in
            guard case .revealed = state else { throw VaultCryptoError.invalidInput("no security code to confirm") }
            state = .pinned
        }
        return try Pin.seal(accountKey: accountKey, vaultId: vaultId, subjectUserId: ownerId, subjectPublicKey: ownerPublicKey, nonce: nonce)
    }
}

/// The owner side of one round (§7, steps 3, 5, 6). Keeps `nO` and the invitee key and
/// commitment as first received; verifies `nI` before showing a code.
public final class InvitationOwner: Sendable {
    private enum State {
        case responded
        case revealed(code: String)
        case completed
    }

    public let inviteId: ObjectId
    public let vaultId: ObjectId
    public let inviteeId: ObjectId
    /// `IK_i_pub` attached by the server at accept (this round's snapshot).
    public let inviteePublicKey: Data
    public let commitment: Data
    public let identityKey: IdentityKey
    private let nonce: Data
    private let state = Mutex(State.responded)

    public convenience init(
        inviteId: ObjectId, vaultId: ObjectId, inviteeId: ObjectId, inviteePublicKey: Data, commitment: Data, identityKey: IdentityKey
    ) throws {
        try self.init(
            inviteId: inviteId, vaultId: vaultId, inviteeId: inviteeId, inviteePublicKey: inviteePublicKey,
            commitment: commitment, identityKey: identityKey, random: SystemRandom()
        )
    }

    init(
        inviteId: ObjectId, vaultId: ObjectId, inviteeId: ObjectId, inviteePublicKey: Data,
        commitment: Data, identityKey: IdentityKey, random: some RandomSource
    ) throws {
        self.inviteId = inviteId
        self.vaultId = vaultId
        self.inviteeId = inviteeId
        self.inviteePublicKey = try P256Codec.validatedPublicKey(inviteePublicKey)
        self.commitment = try Primitives.expectLength(commitment, 32, "commitment")
        self.identityKey = identityKey
        nonce = random.bytes(VaultCrypto.protocolNonceSize)
    }

    /// `nO` for `POST /invites/:id/respond`.
    public var ownerNonce: Data { nonce }

    /// Step 5: verifies `nI` against the commitment (`commitment` → abort, start over) and
    /// returns the code. Only one reveal per round.
    public func receiveInviteeNonce(_ inviteeNonce: Data) throws -> String {
        try Invitation.verifyCommitment(
            commitment, inviteId: inviteId, vaultId: vaultId, inviteePublicKey: inviteePublicKey, inviteeNonce: inviteeNonce
        )
        let code = try Invitation.securityCode(
            inviteId: inviteId, vaultId: vaultId, ownerPublicKey: identityKey.publicKeyData,
            inviteePublicKey: inviteePublicKey, ownerNonce: nonce, inviteeNonce: inviteeNonce
        )
        try state.withLock { state in
            guard case .responded = state else { throw VaultCryptoError.invalidInput("invitee nonce already received") }
            state = .revealed(code: code)
        }
        return code
    }

    /// Step 6, after "Codes match": the grant and `memberPin` for
    /// `POST /vaults/:id/members/:userId/grant` ✱, both bound to the invitee key the code covered.
    public func complete(vaultKey: VaultKey, ownerId: ObjectId, accountKey: AccountKey) throws -> (grant: VaultGrant, memberPin: Data) {
        try state.withLock { state in
            guard case .revealed = state else { throw VaultCryptoError.invalidInput("no security code to confirm") }
            state = .completed
        }
        let grant = try VaultGrant.create(
            vaultKey: vaultKey, vaultId: vaultId, granter: identityKey, granterId: ownerId,
            memberId: inviteeId, memberPublicKey: inviteePublicKey
        )
        let pin = try Pin.seal(accountKey: accountKey, vaultId: vaultId, subjectUserId: inviteeId, subjectPublicKey: inviteePublicKey)
        return (grant, pin)
    }
}
