import APIKit
import Foundation
import Synchronization

/// One client of a ``FakeServer``: its own tokens (one device), an offline switch and call counts.
final class FakeAPI: TermioAPI {
    let server: FakeServer
    private let tokens = Mutex<AuthTokens?>(nil)
    private let offline = Mutex(false)
    private let eventsMuted = Mutex(false)
    private let counts = Mutex<[String: Int]>([:])

    init(server: FakeServer) {
        self.server = server
    }

    // MARK: Test hooks

    /// Every call throws `APIClientError.transport("offline")`; SSE delivers nothing.
    func setOffline(_ value: Bool) { offline.withLock { $0 = value } }

    var isOffline: Bool { offline.withLock { $0 } }

    /// SSE delivers nothing while muted; requests still work.
    func setEventsMuted(_ value: Bool) { eventsMuted.withLock { $0 = value } }

    var hearsEvents: Bool { !isOffline && !eventsMuted.withLock { $0 } }

    /// Calls of methods whose name starts with `prefix` (e.g. `"changes"`).
    func callCount(_ prefix: String) -> Int {
        counts.withLock { $0.filter { $0.key.hasPrefix(prefix) }.values.reduce(0, +) }
    }

    private func online(_ name: String) throws {
        counts.withLock { $0[name, default: 0] += 1 }
        if isOffline { throw APIClientError.transport("offline") }
    }

    private func caller(_ name: String = #function) async throws -> Caller {
        try online(name)
        return try await server.authenticate(tokens.withLock { $0?.accessToken })
    }

    private func store(_ session: APIAuthSession) -> APIAuthSession {
        tokens.withLock {
            $0 = AuthTokens(
                accessToken: session.accessToken, refreshToken: session.refreshToken, deviceId: session.deviceId, userId: session.user.id
            )
        }
        return session
    }

    // MARK: Auth

    func register(_ request: APIRegisterRequest) async throws -> APIAuthSession {
        try online(#function)
        return try await store(server.register(request))
    }

    func login(_ request: APILoginRequest) async throws -> APIAuthSession {
        try online(#function)
        return try await store(server.login(request))
    }

    func logout() async throws {
        let current = tokens.withLock { value in
            defer { value = nil }
            return value
        }
        try online(#function)
        guard let current, let caller = try? await server.authenticate(current.accessToken) else { return }
        await server.removeDevice(caller.deviceId)
    }

    func changePassword(current: String, new: String) async throws {
        try await server.changePassword(caller(), current: current)
    }

    var isSignedIn: Bool { tokens.withLock { $0 != nil } }

    func storedTokens() -> AuthTokens? { tokens.withLock { $0 } }

    // MARK: Me and devices

    func me() async throws -> APIUser {
        let caller = try await caller()
        return await server.apiUser(caller.userId)
    }

    func updateMe(name: String) async throws -> APIUser { try await server.updateMe(caller(), name: name) }
    func devices() async throws -> [APIDevice] { try await server.listDevices(caller()) }
    func deleteDevice(id: String) async throws { try await server.deleteDevice(caller(), id: id) }
    func signOutAllDevices() async throws -> Int { try await server.signOutAll(caller()) }

    // MARK: Keys

    func keyBundle() async throws -> APIKeyBundle? { try await server.keyBundle(caller()) }

    func putKeyBundle(_ body: APIPutKeyBundleRequest, proof: Data) async throws -> APIKeyBundle {
        try await server.putKeyBundle(caller(), body, proof: proof)
    }

    func deviceKeys() async throws -> APIDeviceKeys { try await server.deviceKeys(caller()) }

    func putDeviceKeys(publicKey: String, grant: APIDeviceGrant, proof: Data) async throws -> APIDeviceKeys {
        try await server.putDeviceKeys(caller(), publicKey: publicKey, grant: grant, proof: proof)
    }

    func putRecoveryWrap(_ recoveryWrap: String, proof: Data) async throws {
        try await server.putRecoveryWrap(caller(), recoveryWrap, proof: proof)
    }

    func identity(userId: String) async throws -> APIIdentity { try await server.identity(caller(), userId: userId) }

    // MARK: Pairing

    func createPairing(devicePublicKey: String, commitment: String) async throws -> APICreatedPairing {
        try await server.createPairing(caller(), devicePublicKey: devicePublicKey, commitment: commitment)
    }

    func openPairings() async throws -> [APIPairingRequest] { try await server.openPairings(caller()) }
    func pairing(id: String) async throws -> APIPairingRequest { try await server.pairing(caller(), id: id) }

    func respondPairing(id: String, approverPublicKey: String) async throws -> APIPairingRequest {
        try await server.respondPairing(caller(), id: id, approverPublicKey: approverPublicKey)
    }

    func revealPairing(id: String, nonce: String) async throws -> APIPairingRequest {
        try await server.revealPairing(caller(), id: id, nonce: nonce)
    }

    func approvePairing(id: String, wrap: String, proof: Data) async throws -> APIPairingRequest {
        try await server.approvePairing(caller(), id: id, wrap: wrap, proof: proof)
    }

    func denyPairing(id: String) async throws -> APIPairingRequest { try await server.denyPairing(caller(), id: id) }

    // MARK: Vaults and members

    func vaults() async throws -> [APIVault] { try await server.listVaults(caller()) }
    func vault(id: String) async throws -> APIVault { try await server.vault(caller(), id: id) }

    func createVault(_ body: APICreateVaultRequest, proof: Data) async throws -> APIVault {
        try await server.createVault(caller(), body, proof: proof)
    }

    func renameVault(id: String, name: String) async throws -> APIVault { try await server.renameVault(caller(), id: id, name: name) }
    func deleteVault(id: String, proof: Data) async throws { try await server.deleteVault(caller(), id: id, proof: proof) }
    func members(vaultId: String) async throws -> [APIMember] { try await server.members(caller(), vaultId: vaultId) }

    func setRole(vaultId: String, userId: String, role: APIRole) async throws -> APIMember {
        try await server.setRole(caller(), vaultId: vaultId, userId: userId, role: role)
    }

    func removeMember(vaultId: String, userId: String) async throws {
        try await server.removeMember(caller(), vaultId: vaultId, userId: userId)
    }

    func leaveVault(vaultId: String) async throws { try await server.leaveVault(caller(), vaultId: vaultId) }

    func grantMember(vaultId: String, userId: String, _ body: APIGrantMemberRequest, proof: Data) async throws -> APIMember {
        try await server.grantMember(caller(), vaultId: vaultId, userId: userId, body, proof: proof)
    }

    func putOwnerPin(vaultId: String, ownerPin: String, proof: Data) async throws -> APIMember {
        try await server.putOwnerPin(caller(), vaultId: vaultId, ownerPin: ownerPin, proof: proof)
    }

    func rotateVault(vaultId: String, _ body: APIRotateVaultRequest, proof: Data) async throws -> APIRotateVaultResponse {
        try await server.rotateVault(caller(), vaultId: vaultId, body, proof: proof)
    }

    // MARK: Invitations

    func createInvite(vaultId: String, email: String, role: APIRole) async throws -> APIInvitation {
        try await server.createInvite(caller(), vaultId: vaultId, email: email, role: role)
    }

    func invites() async throws -> APIInvites { try await server.listInvites(caller()) }
    func invite(id: String) async throws -> APIInvitation { try await server.invite(caller(), id: id) }

    func acceptInvite(id: String, commitment: String) async throws -> APIInvitation {
        try await server.acceptInvite(caller(), id: id, commitment: commitment)
    }

    func respondInvite(id: String, nonce: String) async throws -> APIInvitation {
        try await server.respondInvite(caller(), id: id, nonce: nonce)
    }

    func revealInvite(id: String, nonce: String) async throws -> APIInvitation {
        try await server.revealInvite(caller(), id: id, nonce: nonce)
    }

    func restartInvite(id: String) async throws -> APIInvitation { try await server.restartInvite(caller(), id: id) }
    func declineInvite(id: String) async throws -> APIInvitation { try await server.closeInvite(caller(), id: id, as: .declined) }
    func cancelInvite(id: String) async throws -> APIInvitation { try await server.closeInvite(caller(), id: id, as: .cancelled) }

    // MARK: Items

    func changes(vaultId: String, cursor: Int, limit: Int?) async throws -> APIChanges {
        try await server.changes(caller(), vaultId: vaultId, cursor: cursor, limit: limit)
    }

    func putItem(vaultId: String, itemId: String, _ body: APIPutItemRequest) async throws -> APIItemEnvelope {
        try await server.putItem(caller(), vaultId: vaultId, itemId: itemId, body)
    }

    func deleteItem(vaultId: String, itemId: String, baseRev: Int) async throws -> APIItemEnvelope {
        try await server.deleteItem(caller(), vaultId: vaultId, itemId: itemId, baseRev: baseRev)
    }

    func batch(vaultId: String, _ body: APIBatchRequest) async throws -> APIBatchResponse {
        try await server.batch(caller(), vaultId: vaultId, body)
    }

    // MARK: SSE

    func syncEvents() -> AsyncStream<SyncEvent> {
        guard let tokens = storedTokens() else { return AsyncStream { $0.finish() } }
        return server.hub.subscribe(userId: tokens.userId, deviceId: tokens.deviceId) { [weak self] in !(self?.hearsEvents ?? false) }
    }
}
