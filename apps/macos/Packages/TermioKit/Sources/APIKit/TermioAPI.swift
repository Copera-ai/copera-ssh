import Foundation

/// One `/sync/events` notification (`docs/api.md`, "SSE").
public enum SyncEvent: Sendable, Equatable {
    /// The stream opened (HTTP 200).
    case connected
    /// The stream dropped; the client reconnects on its own.
    case disconnected
    /// A vault's `changeSeq` moved: pull `changes` from your cursor.
    case vault(vaultId: String, changeSeq: Int)
    /// Vault metadata or membership changed: refetch `GET /vaults`.
    case membership(vaultId: String, reason: APIMembershipReason, userId: String?)
    /// An invitation the caller is party to changed.
    case invite(id: String, vaultId: String, status: APIInvitationStatus)
    /// A pairing request of the account changed.
    case pairing(APIPairingRequest)
}

/// The Termio HTTP API. ``APIClient`` conforms; tests write fakes against it.
/// ✱ routes take `proof` (raw ownerProof bytes), sent as `X-Key-Proof: b64url(proof)`.
public protocol TermioAPI: Sendable {
    // MARK: Auth (register/login store tokens; logout clears them even if the call fails)

    func register(_ request: APIRegisterRequest) async throws -> APIAuthSession
    func login(_ request: APILoginRequest) async throws -> APIAuthSession
    func logout() async throws
    func changePassword(current: String, new: String) async throws
    var isSignedIn: Bool { get }
    /// `nil` when signed out. Never log the result.
    func storedTokens() -> AuthTokens?

    // MARK: Me and devices

    func me() async throws -> APIUser
    func updateMe(name: String) async throws -> APIUser
    func devices() async throws -> [APIDevice]
    func deleteDevice(id: String) async throws
    func signOutAllDevices() async throws -> Int

    // MARK: Keys

    /// `nil` before key setup (`404`).
    func keyBundle() async throws -> APIKeyBundle?
    func putKeyBundle(_ body: APIPutKeyBundleRequest, proof: Data) async throws -> APIKeyBundle
    func deviceKeys() async throws -> APIDeviceKeys
    func putDeviceKeys(publicKey: String, grant: APIDeviceGrant, proof: Data) async throws -> APIDeviceKeys
    func putRecoveryWrap(_ recoveryWrap: String, proof: Data) async throws
    func identity(userId: String) async throws -> APIIdentity

    // MARK: Pairing

    func createPairing(devicePublicKey: String, commitment: String) async throws -> APICreatedPairing
    func openPairings() async throws -> [APIPairingRequest]
    func pairing(id: String) async throws -> APIPairingRequest
    func respondPairing(id: String, approverPublicKey: String) async throws -> APIPairingRequest
    func revealPairing(id: String, nonce: String) async throws -> APIPairingRequest
    func approvePairing(id: String, wrap: String, proof: Data) async throws -> APIPairingRequest
    func denyPairing(id: String) async throws -> APIPairingRequest

    // MARK: Vaults and members

    func vaults() async throws -> [APIVault]
    func vault(id: String) async throws -> APIVault
    func createVault(_ body: APICreateVaultRequest, proof: Data) async throws -> APIVault
    func renameVault(id: String, name: String) async throws -> APIVault
    func deleteVault(id: String, proof: Data) async throws
    func members(vaultId: String) async throws -> [APIMember]
    func setRole(vaultId: String, userId: String, role: APIRole) async throws -> APIMember
    func removeMember(vaultId: String, userId: String) async throws
    func leaveVault(vaultId: String) async throws
    func grantMember(vaultId: String, userId: String, _ body: APIGrantMemberRequest, proof: Data) async throws -> APIMember
    func putOwnerPin(vaultId: String, ownerPin: String, proof: Data) async throws -> APIMember
    func rotateVault(vaultId: String, _ body: APIRotateVaultRequest, proof: Data) async throws -> APIRotateVaultResponse

    // MARK: Invitations

    func createInvite(vaultId: String, email: String, role: APIRole) async throws -> APIInvitation
    func invites() async throws -> APIInvites
    func invite(id: String) async throws -> APIInvitation
    func acceptInvite(id: String, commitment: String) async throws -> APIInvitation
    func respondInvite(id: String, nonce: String) async throws -> APIInvitation
    func revealInvite(id: String, nonce: String) async throws -> APIInvitation
    func restartInvite(id: String) async throws -> APIInvitation
    func declineInvite(id: String) async throws -> APIInvitation
    func cancelInvite(id: String) async throws -> APIInvitation

    // MARK: Items

    func changes(vaultId: String, cursor: Int, limit: Int?) async throws -> APIChanges
    func putItem(vaultId: String, itemId: String, _ body: APIPutItemRequest) async throws -> APIItemEnvelope
    func deleteItem(vaultId: String, itemId: String, baseRev: Int) async throws -> APIItemEnvelope
    func batch(vaultId: String, _ body: APIBatchRequest) async throws -> APIBatchResponse

    // MARK: SSE

    /// `/sync/events`, reconnecting until the consumer stops iterating or the
    /// session is gone (the stream then finishes).
    func syncEvents() -> AsyncStream<SyncEvent>
}
