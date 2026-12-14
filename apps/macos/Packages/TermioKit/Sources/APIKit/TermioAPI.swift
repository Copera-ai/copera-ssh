import Foundation

/// One `/events` notification (`docs/api.md`, "SSE").
public enum SyncEvent: Sendable, Equatable {
    /// The stream opened (HTTP 200).
    case connected
    /// The stream dropped; the client reconnects on its own.
    case disconnected
    /// A vault's `changeSeq` moved: pull `changes` from your cursor.
    case vault(vaultId: String, changeSeq: Int)
    /// Vault metadata or membership changed: refetch `GET /vaults`.
    case membership(vaultId: String, reason: APIMembershipReason, userId: String?)
    /// A verification the caller is party to changed.
    case verification(id: String, vaultId: String, status: APIVerificationStatus, round: Int)
    /// A pairing request of the account changed.
    case pairing(APIPairingRequest)
}

/// The Copera SSH sync API. ``APIClient`` conforms; tests write fakes against it.
/// ✱ routes take `proof` (raw ownerProof bytes), sent as `X-Key-Proof: b64url(proof)`.
public protocol TermioAPI: Sendable {
    // MARK: Sign in (Copera OAuth; tokens live in the client's ``TokenStore``)

    /// Browser sign-in (code + PKCE, loopback redirect); stores the grant on success.
    @discardableResult
    func signIn(timeout: Duration, openURL: @escaping @Sendable (URL) async -> Bool) async throws -> CoperaAccount?
    /// Stores tokens minted elsewhere (DEBUG `acct token`, local dev tokens).
    func adoptTokens(accessToken: String, refreshToken: String, expiresIn: TimeInterval) throws
    /// `DELETE /devices/current` + `POST /oauth/revoke` (best effort), then forgets the tokens.
    func signOut() async
    var isSignedIn: Bool { get }
    /// `nil` when signed out. Never log the result.
    func storedTokens() -> AuthTokens?

    // MARK: Session and devices

    func currentSession() async throws -> APISession
    /// `POST /devices`: binds this grant to a (new or re-bound) device.
    func bindDevice(_ body: APIBindDeviceRequest) async throws -> APIDevice
    func devices() async throws -> [APIDevice]
    /// Also revokes that device's OAuth grant.
    func deleteDevice(id: String) async throws
    /// Revokes the grants of every other device of this member (devices and key grants stay).
    func signOutOtherDevices() async throws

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

    // MARK: Vaults (`docs/api-sharing.md`)

    func vaults() async throws -> [APIVault]
    func vault(id: String) async throws -> APIVault
    func createVault(_ body: APICreateVaultRequest, proof: Data) async throws -> APIVault
    func renameVault(id: String, name: String) async throws -> APIVault
    func deleteVault(id: String, proof: Data) async throws
    func rotateVault(vaultId: String, _ body: APIRotateVaultRequest, proof: Data) async throws -> APIRotateVaultResponse
    func transferOwnership(vaultId: String, to userId: String, proof: Data) async throws -> APIVault

    // MARK: Access principals

    func access(vaultId: String) async throws -> [APIAccessEntry]
    func putAccess(vaultId: String, _ body: APIPutAccessRequest, proof: Data) async throws -> APIAccessEntry
    func updateAccess(
        vaultId: String, principalType: APIPrincipalType, principalId: String, role: APIRole, proof: Data
    ) async throws -> APIAccessEntry
    func deleteAccess(vaultId: String, principalType: APIPrincipalType, principalId: String) async throws

    // MARK: Members, grants, pins

    func members(vaultId: String) async throws -> [APIMember]
    func grantMember(vaultId: String, userId: String, grant: APIVaultGrant, proof: Data) async throws -> APIMember
    func putPin(vaultId: String, subjectId: String, kind: APIPinKind, pin: String, proof: Data) async throws -> APIPin
    func leaveVault(vaultId: String) async throws

    // MARK: Directory (cursor paged)

    func directoryMembers(query: String?, cursor: String?, limit: Int?) async throws -> APIPage<APIDirectoryMember>
    func directoryTeams(query: String?, cursor: String?, limit: Int?) async throws -> APIPage<APIDirectoryTeam>

    // MARK: Verifications (optional security code)

    func createVerification(vaultId: String, userId: String) async throws -> APIVerification
    func verifications() async throws -> APIVerifications
    func verification(id: String) async throws -> APIVerification
    func acceptVerification(id: String, commitment: String) async throws -> APIVerification
    func respondVerification(id: String, round: Int, nonce: String) async throws -> APIVerification
    func revealVerification(id: String, round: Int, nonce: String) async throws -> APIVerification
    /// ✱ Stores the caller's `verified` pin about the other party.
    func confirmVerification(id: String, round: Int, pin: String, proof: Data) async throws -> APIVerification
    func restartVerification(id: String) async throws -> APIVerification
    func declineVerification(id: String) async throws -> APIVerification
    func cancelVerification(id: String) async throws -> APIVerification

    // MARK: Items

    func changes(vaultId: String, cursor: Int, limit: Int?) async throws -> APIChanges
    func putItem(vaultId: String, itemId: String, _ body: APIPutItemRequest) async throws -> APIItemEnvelope
    func deleteItem(vaultId: String, itemId: String, baseRev: Int) async throws -> APIItemEnvelope
    func batch(vaultId: String, _ body: APIBatchRequest) async throws -> APIBatchResponse

    // MARK: SSE

    /// `/events`, reconnecting until the consumer stops iterating or the
    /// session is gone (the stream then finishes).
    func syncEvents() -> AsyncStream<SyncEvent>
}

extension TermioAPI {
    /// ``signIn(timeout:openURL:)`` with ``CoperaOAuth/attemptTimeout``.
    @discardableResult
    public func signIn(openURL: @escaping @Sendable (URL) async -> Bool) async throws -> CoperaAccount? {
        try await signIn(timeout: CoperaOAuth.attemptTimeout, openURL: openURL)
    }

    /// ``adoptTokens(accessToken:refreshToken:expiresIn:)`` with Copera's 1 h access lifetime.
    public func adoptTokens(accessToken: String, refreshToken: String) throws {
        try adoptTokens(accessToken: accessToken, refreshToken: refreshToken, expiresIn: 3600)
    }
}
