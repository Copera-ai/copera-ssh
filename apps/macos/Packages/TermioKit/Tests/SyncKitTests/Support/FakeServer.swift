import APIKit
import CryptoKit
import Foundation
import Synchronization
import VaultCrypto

/// The authenticated caller of one fake request (a grant bound to a device).
struct Caller: Sendable, Equatable {
    let userId: String
    let deviceId: String
}

/// One Copera OAuth grant of a member: its tokens work until it is killed. `deviceId` is nil
/// until `POST /devices`.
struct FakeGrant: Sendable, Equatable {
    let id: String
    let userId: String
    var deviceId: String?
}

/// One accepted item write, in server order (tests check push ordering with it).
struct WriteRecord: Sendable, Equatable {
    let vaultId: String
    let itemId: String
    let deleted: Bool
}

/// An in-memory Copera SSH API server (`docs/api.md`, `docs/api-sharing.md`): members signed in
/// through a simulated Copera OAuth (no passwords), grants, devices, pairing, vaults with access
/// principals (people and server-side teams) reconciled into pending/active members, grants,
/// pins, rotation, owner transfer and succession, verifications, the directory, sealed items and
/// SSE. It enforces the documented checks in their documented order and never opens a blob.
/// Every `FakeAPI` is one client of it.
actor FakeServer {
    struct User {
        var id: String
        var email: String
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
        var state: APIMemberState = .pending
        var grant: APIVaultGrant?
        var everGranted = false
        /// Join order (succession picks the earliest-joined active member).
        var joined: Int
    }

    struct AccessEntry: Equatable {
        var principalType: APIPrincipalType
        var principalId: String
        var role: APIRole
        var addedBy: String
    }

    struct Vault {
        var id: String
        var name: String
        var kind: APIVaultKind
        var ownerId: String
        var keyVersion = 1
        var changeSeq = 0
        var rotationPending = false
        var access: [AccessEntry] = []
        var members: [Member] = []
        var items: [String: APIItemEnvelope] = [:]

        var memberIds: Set<String> { Set(members.map(\.userId)) }
        var activeIds: Set<String> { Set(members.filter { $0.state == .active }.map(\.userId)) }
        var managerIds: Set<String> { Set(members.filter { $0.role.isManagerOrAbove }.map(\.userId)) }
        func member(_ userId: String) -> Member? { members.first { $0.userId == userId } }
        func entry(_ type: APIPrincipalType, _ id: String) -> AccessEntry? {
            access.first { $0.principalType == type && $0.principalId == id }
        }
    }

    /// A Copera team (server side): its participants are workspace members.
    struct Team {
        var id: String
        var name: String
        var participants: [String]
    }

    struct StoredPin {
        var kind: APIPinKind
        var pin: String
    }

    static let date = "2026-01-01T00:00:00.000Z"
    /// The single Copera workspace every fake member belongs to.
    static let workspaceId = "64f0000000000000000000aa"
    static let workspaceName = "Fixture Workspace"

    var users: [String: User] = [:]
    var devices: [String: Device] = [:]
    /// Live OAuth grants by id; killing one makes its tokens fail with `notSignedIn`.
    var grants: [String: FakeGrant] = [:]
    /// Access token → grant id.
    var accessTokens: [String: String] = [:]
    var pairings: [String: (request: APIPairingRequest, userId: String)] = [:]
    var vaults: [String: Vault] = [:]
    var vaultOrder: [String] = []
    var teams: [String: Team] = [:]
    var teamOrder: [String] = []
    /// Members removed from the Copera workspace (no longer in any directory or vault).
    var removedFromWorkspace: Set<String> = []
    /// `vaultId/pinnerId/subjectId` → pin.
    var pins: [String: StoredPin] = [:]
    var verifications: [String: APIVerification] = [:]
    var verificationOrder: [String] = []
    /// Directory page size (small, so cursor paging is exercised).
    var directoryPageSize = 2
    /// Accepted item writes in order (rotation re-seals are not listed).
    var writeLog: [WriteRecord] = []
    /// Writes refused with `409 VERSION_CONFLICT` (proves the rebase path ran).
    var versionConflicts = 0
    /// `changes` page size when the client passes no limit (small, so paging is exercised).
    var pageLimit = 2
    /// `vaultId/userId` → the grant shown instead of the member's real one (simulates a member
    /// record that has not caught up with a rotation yet).
    var withheldGrants: [String: APIVaultGrant] = [:]
    /// Every item write is refused with this error while set.
    var writeRefusal: APIError?
    /// Only the writes to this vault (nil: to all), after so many that are accepted.
    var refusedVault: String?
    var acceptedBeforeRefusal = 0
    /// Every new recovery wrap is refused with this error while set.
    var recoveryRefusal: APIError?
    /// The answer to a write carries another blob than the one stored.
    var echoesJunk = false
    /// Vaults whose rotations the server refuses.
    var refusedRotations: [String: APIError] = [:]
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
        _ status: Int, _ code: APIErrorCode, rev: Int? = nil, keyVersion: Int? = nil, conflicts: [APIRevConflict]? = nil,
        teamIds: [String]? = nil, verificationId: String? = nil
    ) -> APIError {
        APIError(
            status: status, code: code, message: code.rawValue, rev: rev, keyVersion: keyVersion, conflicts: conflicts,
            teamIds: teamIds, verificationId: verificationId
        )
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

    /// The live grant behind `token` (bound or not); a dead or unknown token is `notSignedIn`.
    func grant(_ token: String?) throws -> FakeGrant {
        guard let token, let id = accessTokens[token], let grant = grants[id] else { throw APIClientError.notSignedIn }
        return grant
    }

    /// Every route but `GET /session` and `POST /devices`: the grant must be bound to a device,
    /// otherwise `409 DEVICE_NOT_REGISTERED` (no `APIErrorCode` case yet, so it decodes to `.unknown`).
    func authenticate(_ token: String?) throws -> Caller {
        let grant = try grant(token)
        guard let deviceId = grant.deviceId else {
            throw APIError(status: 409, code: .unknown, message: "DEVICE_NOT_REGISTERED")
        }
        return Caller(userId: grant.userId, deviceId: deviceId)
    }

    /// ✱ routes: `SHA-256(proof) == ownerProofHash`.
    func requireProof(_ caller: Caller, _ proof: Data) throws {
        guard let bundle = users[caller.userId]?.bundle else { throw Self.fail(409, .keysNotSetUp) }
        guard Self.sha256(proof).base64URLString == bundle.ownerProofHash else { throw Self.fail(403, .invalidKeyProof) }
    }

    func apiSession(_ grant: FakeGrant) -> APISession {
        let user = users[grant.userId]
        return APISession(
            userId: grant.userId, workspaceId: Self.workspaceId, workspaceName: Self.workspaceName, name: user?.name ?? "",
            email: user?.email ?? "", hasKeys: user?.bundle != nil, deviceId: grant.deviceId
        )
    }

    // MARK: Copera sign-in (simulated browser)

    /// What the Copera consent page + code exchange produce: a new grant for the member with this
    /// email (created on first use: 24-hex id, name from the email). Never touches a device.
    func issueGrant(email: String) -> (tokens: AuthTokens, account: CoperaAccount) {
        let email = email.lowercased()
        let userId: String
        if let existing = users.values.first(where: { $0.email == email }) {
            userId = existing.id
        } else {
            userId = newId()
            let name = email.components(separatedBy: "@")[0].capitalized
            users[userId] = User(id: userId, email: email, name: name)
        }
        let grant = FakeGrant(id: newId(), userId: userId)
        grants[grant.id] = grant
        let token = "access-\(newId())"
        accessTokens[token] = grant.id
        let tokens = AuthTokens(accessToken: token, refreshToken: "refresh-\(newId())", expiresAt: Date().addingTimeInterval(3600))
        let user = users[userId]
        return (tokens, CoperaAccount(name: user?.name ?? "", email: email, workspaceName: Self.workspaceName))
    }

    /// Kills a grant: its tokens stop working; its device (and the device's key grant) stay.
    func killGrant(_ id: String) {
        grants[id] = nil
        accessTokens = accessTokens.filter { $0.value != id }
    }

    /// Test hook: Copera revoked the grant bound to `deviceId` (app revoked, grant expired).
    func revokeGrant(deviceId: String) {
        for grant in grants.values where grant.deviceId == deviceId { killGrant(grant.id) }
        hub.disconnect(deviceId: deviceId)
    }

    /// `DELETE /devices/:id` / sign-out: the device, its key grant, its OAuth grant, its open
    /// pairings, its streams.
    func removeDevice(_ id: String) {
        devices[id] = nil
        for grant in grants.values where grant.deviceId == id { killGrant(grant.id) }
        pairings = pairings.filter { $0.value.request.deviceId != id }
        hub.disconnect(deviceId: id)
    }

    // MARK: Session and devices

    func session(_ token: String?) throws -> APISession { try apiSession(grant(token)) }

    /// `POST /devices`: (1) already bound → update; (2) `deviceId` of the same member whose grant
    /// is dead → re-bind it (key grant kept); (3) otherwise a new device without key material.
    func bindDevice(_ token: String?, _ body: APIBindDeviceRequest) throws -> APIDevice {
        var grant = try grant(token)
        if let bound = grant.deviceId, devices[bound] != nil {
            devices[bound]?.name = body.name
            return apiDevice(bound, current: bound)
        }
        let deviceId: String
        if let hint = body.deviceId, devices[hint]?.userId == grant.userId, !isSignedIn(hint) {
            deviceId = hint
            devices[hint]?.name = body.name
        } else {
            deviceId = newId()
            devices[deviceId] = Device(id: deviceId, userId: grant.userId, name: body.name)
        }
        grant.deviceId = deviceId
        grants[grant.id] = grant
        return apiDevice(deviceId, current: deviceId)
    }

    /// `DELETE /devices/current`: the bound device goes; an unbound grant is just killed.
    func signOutCurrent(_ token: String?) {
        guard let grant = try? grant(token) else { return }
        if let deviceId = grant.deviceId { removeDevice(deviceId) }
        killGrant(grant.id)
    }

    func isSignedIn(_ deviceId: String) -> Bool { grants.values.contains { $0.deviceId == deviceId } }

    func apiDevice(_ id: String, current: String) -> APIDevice {
        let device = devices[id]
        return APIDevice(
            id: id, name: device?.name ?? "", platform: .macos, appVersion: nil, lastSeenAt: Self.date, createdAt: Self.date,
            current: id == current, hasGrant: device?.grant != nil, signedIn: isSignedIn(id)
        )
    }

    /// Devices that hold a key grant or are signed in.
    func listDevices(_ caller: Caller) -> [APIDevice] {
        devices.values.filter { $0.userId == caller.userId && ($0.grant != nil || isSignedIn($0.id)) }
            .sorted { $0.id < $1.id }.map { apiDevice($0.id, current: caller.deviceId) }
    }

    func deleteDevice(_ caller: Caller, id: String) throws {
        guard devices[id]?.userId == caller.userId else { throw Self.fail(400, .notFound) }
        removeDevice(id)
    }

    /// Kills the grants of the member's other devices; devices and key grants stay.
    func signOutOthers(_ caller: Caller) {
        for grant in grants.values where grant.userId == caller.userId && grant.deviceId != caller.deviceId {
            killGrant(grant.id)
            if let deviceId = grant.deviceId { hub.disconnect(deviceId: deviceId) }
        }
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
        if let recoveryRefusal { throw recoveryRefusal }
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
