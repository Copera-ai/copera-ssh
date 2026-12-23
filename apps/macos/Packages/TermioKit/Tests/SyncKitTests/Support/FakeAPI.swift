import APIKit
import Foundation
import Synchronization

/// One client of a ``FakeServer``: its own tokens (one device), the Copera member its simulated
/// browser signs in as, an offline switch and call counts.
final class FakeAPI: TermioAPI {
    let server: FakeServer
    private let tokens = Mutex<AuthTokens?>(nil)
    private let sso: Mutex<String?>
    private let offline = Mutex(false)
    private let eventsMuted = Mutex(false)
    private let counts = Mutex<[String: Int]>([:])
    private let dropped = Mutex<String?>(nil)
    private let lost = Mutex<String?>(nil)
    private let offlineAfterLoss = Mutex(false)
    private let afterPin = Mutex<(@Sendable () async throws -> Void)?>(nil)

    /// `email`: who completes the Copera consent page on ``signIn(timeout:openURL:)``.
    init(server: FakeServer, email: String? = nil) {
        self.server = server
        sso = Mutex(email)
    }

    // MARK: Test hooks

    /// The member the next browser sign-in picks (nil = the user denies consent).
    var ssoEmail: String? {
        get { sso.withLock { $0 } }
        set { sso.withLock { $0 = newValue } }
    }

    /// The live grant of the stored tokens, as the server sees it (nil when signed out or dead).
    func currentGrant() async -> FakeGrant? { try? await server.grant(tokens.withLock { $0?.accessToken }) }

    /// The signed-in member id (server side).
    func memberId() async -> String? { await currentGrant()?.userId }

    /// The device bound to the current grant (server side).
    func deviceId() async -> String? { await currentGrant()?.deviceId }

    /// Every call throws `APIClientError.unreachable("offline")`; SSE delivers nothing.
    func setOffline(_ value: Bool) { offline.withLock { $0 = value } }

    var isOffline: Bool { offline.withLock { $0 } }

    /// SSE delivers nothing while muted; requests still work.
    func setEventsMuted(_ value: Bool) { eventsMuted.withLock { $0 = value } }

    var hearsEvents: Bool { !isOffline && !eventsMuted.withLock { $0 } }

    /// The next call of a method whose name starts with `prefix` never reaches the server.
    func dropNext(_ prefix: String) { dropped.withLock { $0 = prefix } }

    /// The server handles the next call of a method whose name starts with `prefix`, and its
    /// answer never arrives. `thenOffline`: the connection is down from then on.
    func loseAnswer(_ prefix: String, thenOffline: Bool = false) {
        offlineAfterLoss.withLock { $0 = thenOffline }
        lost.withLock { $0 = prefix }
    }

    /// Runs a write and forgets its answer when ``loseAnswer(_:thenOffline:)`` asked for it.
    private func answered<T: Sendable>(_ name: String = #function, _ call: () async throws -> T) async throws -> T {
        let result = try await call()
        guard Self.take(lost, name) else { return result }
        if offlineAfterLoss.withLock({ $0 }) { setOffline(true) }
        throw APIClientError.transport("the answer was lost")
    }

    private static func take(_ armed: borrowing Mutex<String?>, _ name: String) -> Bool {
        armed.withLock { prefix in
            guard let wanted = prefix, name.hasPrefix(wanted) else { return false }
            prefix = nil
            return true
        }
    }

    /// Runs once, after the server stored the next pin and before its answer arrives.
    func afterNextPin(_ work: @escaping @Sendable () async throws -> Void) { afterPin.withLock { $0 = work } }

    /// Calls of methods whose name starts with `prefix` (e.g. `"changes"`).
    func callCount(_ prefix: String) -> Int {
        counts.withLock { $0.filter { $0.key.hasPrefix(prefix) }.values.reduce(0, +) }
    }

    private func online(_ name: String) throws {
        counts.withLock { $0[name, default: 0] += 1 }
        if isOffline { throw APIClientError.unreachable("offline") }
        if Self.take(dropped, name) { throw APIClientError.transport("the request was dropped") }
    }

    /// Like the real client: a dead grant clears the stored tokens and throws `notSignedIn`.
    private func authenticated<T: Sendable>(
        _ name: String, _ check: @Sendable (FakeServer, String?) async throws -> T
    ) async throws -> T {
        try online(name)
        let token = tokens.withLock { $0?.accessToken }
        do {
            return try await check(server, token)
        } catch APIClientError.notSignedIn {
            tokens.withLock { if $0?.accessToken == token { $0 = nil } }
            throw APIClientError.notSignedIn
        }
    }

    private func caller(_ name: String = #function) async throws -> Caller {
        try await authenticated(name) { try await $0.authenticate($1) }
    }

    // MARK: Sign in

    /// Simulates the browser: no URL is opened; the server issues a grant for ``ssoEmail``.
    func signIn(timeout: Duration, openURL: @escaping @Sendable (URL) async -> Bool) async throws -> CoperaAccount? {
        try online(#function)
        guard let email = ssoEmail else { throw CoperaOAuthError.denied("access_denied") }
        let (issued, account) = await server.issueGrant(email: email)
        tokens.withLock { $0 = issued }
        return account
    }

    func adoptTokens(accessToken: String, refreshToken: String, expiresIn: TimeInterval) throws {
        tokens.withLock {
            $0 = AuthTokens(accessToken: accessToken, refreshToken: refreshToken, expiresAt: Date().addingTimeInterval(expiresIn))
        }
    }

    /// `DELETE /devices/current` (best effort: skipped offline), then forgets the tokens.
    func signOut() async {
        let current = tokens.withLock { value in
            defer { value = nil }
            return value
        }
        counts.withLock { $0[#function, default: 0] += 1 }
        guard let current, !isOffline else { return }
        await server.signOutCurrent(current.accessToken)
    }

    var isSignedIn: Bool { tokens.withLock { $0 != nil } }

    func storedTokens() -> AuthTokens? { tokens.withLock { $0 } }

    // MARK: Session and devices

    func currentSession() async throws -> APISession {
        try await authenticated(#function) { try await $0.session($1) }
    }

    func bindDevice(_ body: APIBindDeviceRequest) async throws -> APIDevice {
        try await authenticated(#function) { try await $0.bindDevice($1, body) }
    }

    func devices() async throws -> [APIDevice] { try await server.listDevices(caller()) }
    func deleteDevice(id: String) async throws { try await server.deleteDevice(caller(), id: id) }
    func signOutOtherDevices() async throws { try await server.signOutOthers(caller()) }

    // MARK: Keys

    func keyBundle() async throws -> APIKeyBundle? { try await server.keyBundle(caller()) }

    func putKeyBundle(_ body: APIPutKeyBundleRequest, proof: Data) async throws -> APIKeyBundle {
        try await answered { try await server.putKeyBundle(caller("putKeyBundle"), body, proof: proof) }
    }

    func deviceKeys() async throws -> APIDeviceKeys { try await server.deviceKeys(caller()) }

    func putDeviceKeys(publicKey: String, grant: APIDeviceGrant, proof: Data) async throws -> APIDeviceKeys {
        try await server.putDeviceKeys(caller(), publicKey: publicKey, grant: grant, proof: proof)
    }

    func putRecoveryWrap(_ recoveryWrap: String, proof: Data) async throws {
        try await answered { try await server.putRecoveryWrap(caller("putRecoveryWrap"), recoveryWrap, proof: proof) }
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
    func rotateVault(vaultId: String, _ body: APIRotateVaultRequest, proof: Data) async throws -> APIRotateVaultResponse {
        try await server.rotateVault(caller(), vaultId: vaultId, body, proof: proof)
    }

    func transferOwnership(vaultId: String, to userId: String, proof: Data) async throws -> APIVault {
        try await server.transferOwnership(caller(), vaultId: vaultId, to: userId, proof: proof)
    }

    // MARK: Access

    func access(vaultId: String) async throws -> [APIAccessEntry] { try await server.listAccess(caller(), vaultId: vaultId) }

    func putAccess(vaultId: String, _ body: APIPutAccessRequest, proof: Data) async throws -> APIAccessEntry {
        try await server.putAccess(caller(), vaultId: vaultId, body, proof: proof)
    }

    func updateAccess(
        vaultId: String, principalType: APIPrincipalType, principalId: String, role: APIRole, proof: Data
    ) async throws -> APIAccessEntry {
        try await server.updateAccess(caller(), vaultId: vaultId, type: principalType, id: principalId, role: role, proof: proof)
    }

    func deleteAccess(vaultId: String, principalType: APIPrincipalType, principalId: String) async throws {
        try await server.deleteAccess(caller(), vaultId: vaultId, type: principalType, id: principalId)
    }

    // MARK: Members, grants, pins

    func members(vaultId: String) async throws -> [APIMember] { try await server.members(caller(), vaultId: vaultId) }

    func grantMember(vaultId: String, userId: String, grant: APIVaultGrant, proof: Data) async throws -> APIMember {
        try await server.grantMember(caller(), vaultId: vaultId, userId: userId, grant: grant, proof: proof)
    }

    func putPin(vaultId: String, subjectId: String, kind: APIPinKind, pin: String, proof: Data) async throws -> APIPin {
        let stored = try await server.putPin(caller(), vaultId: vaultId, subjectId: subjectId, kind: kind, pin: pin, proof: proof)
        let work = afterPin.withLock { value in
            defer { value = nil }
            return value
        }
        try await work?()
        return stored
    }

    func leaveVault(vaultId: String) async throws { try await server.leaveVault(caller(), vaultId: vaultId) }

    // MARK: Directory

    func directoryMembers(query: String?, cursor: String?, limit: Int?) async throws -> APIPage<APIDirectoryMember> {
        try await server.directoryMembers(caller(), query: query, cursor: cursor, limit: limit)
    }

    func directoryTeams(query: String?, cursor: String?, limit: Int?) async throws -> APIPage<APIDirectoryTeam> {
        try await server.directoryTeams(caller(), query: query, cursor: cursor, limit: limit)
    }

    // MARK: Verifications

    func createVerification(vaultId: String, userId: String) async throws -> APIVerification {
        try await server.createVerification(caller(), vaultId: vaultId, userId: userId)
    }

    func verifications() async throws -> APIVerifications { try await server.listVerifications(caller()) }
    func verification(id: String) async throws -> APIVerification { try await server.verification(caller(), id: id) }

    func acceptVerification(id: String, commitment: String) async throws -> APIVerification {
        try await answered { try await server.acceptVerification(caller("acceptVerification"), id: id, commitment: commitment) }
    }

    func respondVerification(id: String, round: Int, nonce: String) async throws -> APIVerification {
        try await answered { try await server.respondVerification(caller("respondVerification"), id: id, round: round, nonce: nonce) }
    }

    func revealVerification(id: String, round: Int, nonce: String) async throws -> APIVerification {
        try await answered { try await server.revealVerification(caller("revealVerification"), id: id, round: round, nonce: nonce) }
    }

    func confirmVerification(id: String, round: Int, pin: String, proof: Data) async throws -> APIVerification {
        try await answered { try await server.confirmVerification(caller("confirmVerification"), id: id, round: round, pin: pin, proof: proof) }
    }

    func restartVerification(id: String) async throws -> APIVerification { try await server.restartVerification(caller(), id: id) }

    func declineVerification(id: String) async throws -> APIVerification {
        try await server.closeVerification(caller(), id: id, as: .declined)
    }

    func cancelVerification(id: String) async throws -> APIVerification {
        try await server.closeVerification(caller(), id: id, as: .cancelled)
    }

    // MARK: Items

    func changes(vaultId: String, cursor: Int, limit: Int?) async throws -> APIChanges {
        try await server.changes(caller(), vaultId: vaultId, cursor: cursor, limit: limit)
    }

    func putItem(vaultId: String, itemId: String, _ body: APIPutItemRequest) async throws -> APIItemEnvelope {
        try await answered { try await server.putItem(caller("putItem"), vaultId: vaultId, itemId: itemId, body) }
    }

    func deleteItem(vaultId: String, itemId: String, baseRev: Int) async throws -> APIItemEnvelope {
        try await answered { try await server.deleteItem(caller("deleteItem"), vaultId: vaultId, itemId: itemId, baseRev: baseRev) }
    }

    func batch(vaultId: String, _ body: APIBatchRequest) async throws -> APIBatchResponse {
        try await server.batch(caller(), vaultId: vaultId, body)
    }

    // MARK: SSE

    /// Resolves the grant's member and device on the server first (the stream finishes when the
    /// grant is dead or unbound, like the real client's `notSignedIn` stop).
    func syncEvents() -> AsyncStream<SyncEvent> {
        let token = storedTokens()?.accessToken
        let (stream, continuation) = AsyncStream.makeStream(of: SyncEvent.self, bufferingPolicy: .bufferingNewest(64))
        let isMuted: @Sendable () -> Bool = { [weak self] in !(self?.hearsEvents ?? false) }
        let task = Task { [server] in
            guard let caller = try? await server.authenticate(token) else { return continuation.finish() }
            let events = server.hub.subscribe(userId: caller.userId, deviceId: caller.deviceId, isOffline: isMuted)
            for await event in events { continuation.yield(event) }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}
