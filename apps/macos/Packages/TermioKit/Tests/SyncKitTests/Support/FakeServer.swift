import APIKit
import CryptoKit
import Foundation
import Synchronization
import VaultCrypto

/// The authenticated caller of one fake request.
struct Caller: Sendable, Equatable {
    let userId: String
    let deviceId: String
}

/// One accepted item write, in server order (tests check push ordering with it).
struct WriteRecord: Sendable, Equatable {
    let vaultId: String
    let itemId: String
    let deleted: Bool
}

/// An in-memory Termio API server (`docs/api.md`): accounts, devices, pairing, vaults, members,
/// invitations, sealed items and SSE. It enforces the checks the client depends on (key proof,
/// membership, roles, `baseRev`, `keyVersion`, rotation coverage, commitments) and never opens a
/// blob. Every `FakeAPI` is one client of it.
actor FakeServer {
    struct User {
        var id: String
        var email: String
        var password: String
        var name: String
        var bundle: APIKeyBundle?
    }

    struct Device {
        var id: String
        var userId: String
        var name: String
        var publicKey: String?
        var grant: APIDeviceGrant?
    }

    struct Member {
        var userId: String
        var role: APIRole
        var grant: APIVaultGrant?
        var ownerPin: String?
        var memberPin: String?
    }

    struct Vault {
        var id: String
        var name: String
        var kind: APIVaultKind
        var ownerId: String
        var keyVersion = 1
        var changeSeq = 0
        var rotationPending = false
        var members: [Member] = []
        var items: [String: APIItemEnvelope] = [:]

        var memberIds: Set<String> { Set(members.map(\.userId)) }
        func member(_ userId: String) -> Member? { members.first { $0.userId == userId } }
    }

    static let date = "2026-01-01T00:00:00.000Z"

    var users: [String: User] = [:]
    var devices: [String: Device] = [:]
    var sessions: [String: Caller] = [:]
    var pairings: [String: (request: APIPairingRequest, userId: String)] = [:]
    var vaults: [String: Vault] = [:]
    var vaultOrder: [String] = []
    var invitations: [String: APIInvitation] = [:]
    var invitationOrder: [String] = []
    /// Accepted item writes in order (rotation re-seals are not listed).
    var writeLog: [WriteRecord] = []
    /// Writes refused with `409 VERSION_CONFLICT` (proves the rebase path ran).
    var versionConflicts = 0
    /// `changes` page size when the client passes no limit (small, so paging is exercised).
    var pageLimit = 2
    /// `vaultId/userId` → the grant shown instead of the member's real one (simulates a member
    /// record that has not caught up with a rotation yet).
    var withheldGrants: [String: APIVaultGrant] = [:]
    var counter = 0
    nonisolated let hub = EventHub()

    // MARK: Test hooks

    func setPageLimit(_ limit: Int) { pageLimit = limit }

    /// Every stored blob (live items), decoded, for plaintext searches.
    func allBlobs() -> [Data] {
        vaults.values.flatMap { $0.items.values.compactMap { $0.blob.flatMap { Data(base64URL: $0) } } }
    }

    func vaultState(_ id: String) -> Vault? { vaults[id] }

    func items(of vaultId: String) -> [APIItemEnvelope] {
        (vaults[vaultId]?.items.values).map { Array($0) } ?? []
    }

    func writes() -> [WriteRecord] { writeLog }

    /// Keeps showing `userId` its current grant of `vaultId` until ``releaseGrant(vaultId:userId:)``.
    func withholdGrant(vaultId: String, userId: String) {
        withheldGrants["\(vaultId)/\(userId)"] = vaults[vaultId]?.member(userId)?.grant
    }

    func releaseGrant(vaultId: String, userId: String) { withheldGrants["\(vaultId)/\(userId)"] = nil }

    func userId(email: String) -> String? { users.values.first { $0.email == email.lowercased() }?.id }

    // MARK: Helpers

    func newId() -> String {
        counter += 1
        return String(format: "%024x", 0x6500_0000_0000 + counter)
    }

    static func fail(
        _ status: Int, _ code: APIErrorCode, rev: Int? = nil, keyVersion: Int? = nil, conflicts: [APIRevConflict]? = nil
    ) -> APIError {
        APIError(status: status, code: code, message: code.rawValue, rev: rev, keyVersion: keyVersion, conflicts: conflicts)
    }

    static func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    static func hash(label: String, _ parts: Data...) -> Data {
        var hasher = SHA256()
        hasher.update(data: Data("termio/v1/\(label)".utf8))
        for part in parts { hasher.update(data: part) }
        return Data(hasher.finalize())
    }

    static func bytes(_ text: String?, count: Int? = nil) throws -> Data {
        guard let text, let data = Data(base64URL: text), count.map({ data.count == $0 }) ?? true else {
            throw fail(400, .validationError)
        }
        return data
    }

    static func hexBytes(_ id: String) -> Data { Data(hex: id) ?? Data() }

    func authenticate(_ token: String?) throws -> Caller {
        guard let token, let caller = sessions[token] else { throw APIClientError.notSignedIn }
        return caller
    }

    /// ✱ routes: `SHA-256(proof) == ownerProofHash`.
    func requireProof(_ caller: Caller, _ proof: Data) throws {
        guard let bundle = users[caller.userId]?.bundle else { throw Self.fail(409, .keysNotSetUp) }
        guard Self.sha256(proof).base64URLString == bundle.ownerProofHash else { throw Self.fail(403, .invalidKeyProof) }
    }

    func apiUser(_ id: String) -> APIUser {
        let user = users[id]
        return APIUser(id: id, email: user?.email ?? "", name: user?.name ?? "", hasKeys: user?.bundle != nil, createdAt: Self.date)
    }

    // MARK: Auth

    func register(_ request: APIRegisterRequest) throws -> APIAuthSession {
        let email = request.email.lowercased()
        guard !users.values.contains(where: { $0.email == email }) else { throw Self.fail(409, .emailTaken) }
        let user = User(id: newId(), email: email, password: request.password, name: request.name)
        users[user.id] = user
        return openSession(userId: user.id, deviceName: request.deviceName, hint: nil)
    }

    func login(_ request: APILoginRequest) throws -> APIAuthSession {
        guard let user = users.values.first(where: { $0.email == request.email.lowercased() }), user.password == request.password else {
            throw Self.fail(401, .invalidCredentials)
        }
        return openSession(userId: user.id, deviceName: request.deviceName, hint: request.deviceId)
    }

    private func openSession(userId: String, deviceName: String, hint: String?) -> APIAuthSession {
        let deviceId: String
        if let hint, devices[hint]?.userId == userId {
            deviceId = hint
        } else {
            deviceId = newId()
            devices[deviceId] = Device(id: deviceId, userId: userId, name: deviceName)
        }
        let token = "access-\(newId())"
        sessions[token] = Caller(userId: userId, deviceId: deviceId)
        return APIAuthSession(user: apiUser(userId), accessToken: token, refreshToken: "refresh-\(newId())", expiresIn: 900, deviceId: deviceId)
    }

    /// Logout / device removal: the device, its grant, its sessions, its open pairings, its streams.
    func removeDevice(_ id: String) {
        devices[id] = nil
        sessions = sessions.filter { $0.value.deviceId != id }
        pairings = pairings.filter { $0.value.request.deviceId != id }
        hub.disconnect(deviceId: id)
    }

    func changePassword(_ caller: Caller, current: String) throws {
        guard users[caller.userId]?.password == current else { throw Self.fail(403, .wrongPassword) }
    }

    // MARK: Me and devices

    func updateMe(_ caller: Caller, name: String) -> APIUser {
        users[caller.userId]?.name = name
        return apiUser(caller.userId)
    }

    func listDevices(_ caller: Caller) -> [APIDevice] {
        devices.values.filter { $0.userId == caller.userId }.sorted { $0.id < $1.id }.map { device in
            APIDevice(
                id: device.id, name: device.name, platform: .macos, appVersion: nil, lastSeenAt: Self.date, createdAt: Self.date,
                current: device.id == caller.deviceId, hasGrant: device.grant != nil,
                signedIn: sessions.values.contains { $0.deviceId == device.id }
            )
        }
    }

    func deleteDevice(_ caller: Caller, id: String) throws {
        guard devices[id]?.userId == caller.userId else { throw Self.fail(404, .notFound) }
        removeDevice(id)
    }

    func signOutAll(_ caller: Caller) -> Int {
        let before = sessions.count
        sessions = sessions.filter { $0.value.userId != caller.userId || $0.value.deviceId == caller.deviceId }
        return before - sessions.count
    }

    // MARK: Keys

    func keyBundle(_ caller: Caller) -> APIKeyBundle? { users[caller.userId]?.bundle }

    func putKeyBundle(_ caller: Caller, _ body: APIPutKeyBundleRequest, proof: Data) throws -> APIKeyBundle {
        guard users[caller.userId]?.bundle == nil else { throw Self.fail(409, .keysExist) }
        // First setup: no stored hash yet, so the body's hash is the reference.
        guard Self.sha256(proof).base64URLString == body.ownerProofHash else { throw Self.fail(403, .invalidKeyProof) }
        _ = try Self.bytes(body.devicePublicKey, count: 65)
        let bundle = APIKeyBundle(
            identityPublicKey: body.identityPublicKey, identityPrivateWrap: body.identityPrivateWrap,
            recoveryWrap: body.recoveryWrap, ownerProofHash: body.ownerProofHash, createdAt: Self.date
        )
        users[caller.userId]?.bundle = bundle
        devices[caller.deviceId]?.publicKey = body.devicePublicKey
        devices[caller.deviceId]?.grant = body.deviceGrant
        return bundle
    }

    func deviceKeys(_ caller: Caller) -> APIDeviceKeys {
        let device = devices[caller.deviceId]
        return APIDeviceKeys(deviceId: caller.deviceId, publicKey: device?.publicKey, grant: device?.grant)
    }

    func putDeviceKeys(_ caller: Caller, publicKey: String, grant: APIDeviceGrant, proof: Data) throws -> APIDeviceKeys {
        try requireProof(caller, proof)
        _ = try Self.bytes(publicKey, count: 65)
        devices[caller.deviceId]?.publicKey = publicKey
        devices[caller.deviceId]?.grant = grant
        return deviceKeys(caller)
    }

    func putRecoveryWrap(_ caller: Caller, _ wrap: String, proof: Data) throws {
        try requireProof(caller, proof)
        users[caller.userId]?.bundle?.recoveryWrap = wrap
    }

    func identity(_ caller: Caller, userId: String) throws -> APIIdentity {
        guard let key = users[userId]?.bundle?.identityPublicKey else { throw Self.fail(404, .notFound) }
        return APIIdentity(userId: userId, identityPublicKey: key)
    }
}

/// The SSE side: one listener per `syncEvents()` stream. Delivery is skipped while the client is
/// offline (its stream would be down).
final class EventHub: Sendable {
    private struct Listener: Sendable {
        let userId: String
        let deviceId: String
        let continuation: AsyncStream<SyncEvent>.Continuation
        let isOffline: @Sendable () -> Bool
    }

    private let listeners = Mutex<[UUID: Listener]>([:])

    func subscribe(userId: String, deviceId: String, isOffline: @escaping @Sendable () -> Bool) -> AsyncStream<SyncEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: SyncEvent.self, bufferingPolicy: .bufferingNewest(64))
        let id = UUID()
        listeners.withLock { $0[id] = Listener(userId: userId, deviceId: deviceId, continuation: continuation, isOffline: isOffline) }
        continuation.onTermination = { [weak self] _ in _ = self?.listeners.withLock { $0.removeValue(forKey: id) } }
        continuation.yield(.connected)
        return stream
    }

    func send(_ event: SyncEvent, to users: Set<String>) {
        let targets = listeners.withLock { $0.values.filter { users.contains($0.userId) } }
        for target in targets where !target.isOffline() { target.continuation.yield(event) }
    }

    func disconnect(deviceId: String) {
        let targets = listeners.withLock { $0.values.filter { $0.deviceId == deviceId } }
        for target in targets { target.continuation.finish() }
    }
}
