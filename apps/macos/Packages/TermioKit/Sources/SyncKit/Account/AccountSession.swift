import APIKit
import Foundation
import TermioCore
import VaultCrypto

/// Keys of the unlocked account. In memory only; MK is also in the keychain (``KeyStore``).
public struct AccountContext: Sendable {
    public let userId: ObjectId
    public let deviceId: ObjectId
    public let email: String
    public let name: String
    let accountKey: AccountKey
    let identityKey: IdentityKey
}

/// Where the account is in its lifecycle; the app shows one screen per case.
public enum AccountState: Sendable, Equatable {
    /// Sign-in form.
    case signedOut
    /// First device of the account: run ``AccountSession/beginAccountSetup()``.
    case needsKeySetup
    /// The account has keys but this device has none: pair with another device
    /// (``AccountSession/makePairingRequest()``) or use the recovery key
    /// (``AccountSession/recover(recoveryKey:)``).
    case needsDeviceApproval
    /// Unlocked: ``AccountSession/repository`` is running.
    case ready
}

/// What the recovery-key screen shows during setup (§4.3 step 4).
public struct RecoveryKeyConfirmation: Sendable, Equatable {
    /// `XXXX-XXXX-…`, 13 groups. Show once; never log or persist.
    public let recoveryKey: String
    /// 0-based group indexes (ascending) the user must re-type before continuing.
    public let groupsToConfirm: [Int]

    public init(recoveryKey: String, groupsToConfirm: [Int]) {
        self.recoveryKey = recoveryKey
        self.groupsToConfirm = groupsToConfirm
    }
}

/// The account lifecycle: sign in/out, first-run key setup, unlock on launch, recovery key,
/// device pairing, devices. Owns the sync cache and the ``SyncedVaultRepository``.
public actor AccountSession {
    public struct Options: Sendable {
        /// nil = in-memory cache (tests).
        public var cacheDirectory: URL?
        public var deviceName: String
        public var appVersion: String?
        /// Software device keys when false (tests, Macs without SE).
        public var preferSecureEnclave: Bool
        /// Pairing/invitation polling interval (SSE also wakes the flows).
        public var pollInterval: Duration

        public init(
            cacheDirectory: URL? = SyncCache.defaultDirectory(), deviceName: String = APILoginRequest.defaultDeviceName(),
            appVersion: String? = nil, preferSecureEnclave: Bool = true, pollInterval: Duration = .seconds(2)
        ) {
            self.cacheDirectory = cacheDirectory
            self.deviceName = deviceName
            self.appVersion = appVersion
            self.preferSecureEnclave = preferSecureEnclave
            self.pollInterval = pollInterval
        }
    }

    public let api: any TermioAPI
    let keyStore: any KeyStore
    let options: Options

    public private(set) var state: AccountState = .signedOut
    public private(set) var user: APIUser?
    /// Running while `state == .ready`.
    public private(set) var repository: SyncedVaultRepository?
    private(set) var context: AccountContext?
    private var pendingSetup: (setup: AccountSetup, deviceKey: DeviceKey, groups: [Int])?
    private var cache: SyncCache?
    private var subscribers: [UUID: AsyncStream<AccountState>.Continuation] = [:]

    public init(api: any TermioAPI, keyStore: any KeyStore, options: Options = Options()) {
        self.api = api
        self.keyStore = keyStore
        self.options = options
    }

    /// Every state change, starting with the current one.
    public func updates() -> AsyncStream<AccountState> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: AccountState.self, bufferingPolicy: .bufferingNewest(8))
        continuation.yield(state)
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        return stream
    }

    private func unsubscribe(_ id: UUID) { subscribers[id] = nil }

    func setState(_ newState: AccountState) {
        state = newState
        for continuation in subscribers.values { continuation.yield(newState) }
    }

    // MARK: Launch

    /// Unlock on launch (§4.5, §5.1): tokens → MK from the keychain (verified against the cached
    /// or fetched bundle) → identity key → repository. Without MK: device grant → MK. Works
    /// offline when the keychain and the cache already hold everything.
    public func restore() async throws {
        guard let tokens = api.storedTokens() else { return setState(.signedOut) }
        let userId = try Codec.objectId(tokens.userId)
        let deviceId = try Codec.objectId(tokens.deviceId)
        if let stored = try keyStore.loadAccountKey(), stored.userId == userId, stored.deviceId == deviceId {
            let cache = try openCache(userId: tokens.userId)
            var meta = try cache.accountMeta()
            if meta == nil {
                let user = try await api.me()
                guard let bundle = try await api.keyBundle() else { throw SyncError.keysDoNotMatchAccount }
                meta = AccountMeta(userId: user.id, deviceId: tokens.deviceId, email: user.email, name: user.name, bundle: bundle)
            }
            guard let meta else { throw SyncError.locked }
            // Offline launch: the account as last seen (refreshed by the next online `me()`).
            if user == nil {
                user = APIUser(id: meta.userId, email: meta.email, name: meta.name, hasKeys: true, createdAt: meta.bundle.createdAt)
            }
            let identity: IdentityKey
            do {
                identity = try stored.accountKey.verify(bundle: Codec.bundle(meta.bundle), userId: userId)
            } catch {
                throw SyncError.keysDoNotMatchAccount
            }
            let context = AccountContext(
                userId: userId, deviceId: deviceId, email: meta.email, name: meta.name,
                accountKey: stored.accountKey, identityKey: identity
            )
            try await becomeReady(context, meta: meta, cache: cache)
            return
        }
        let user = try await signedInUser()
        try await resolveKeys(for: user, deviceId: deviceId)
    }

    // MARK: Sign in

    public func signIn(email: String, password: String) async throws {
        let previousDevice = api.storedTokens()?.deviceId
        let session = try await api.login(APILoginRequest(
            email: email, password: password, deviceName: options.deviceName, platform: .macos,
            appVersion: options.appVersion, deviceId: previousDevice
        ))
        user = session.user
        try await resolveKeys(for: session.user, deviceId: Codec.objectId(session.deviceId))
    }

    /// Creates an account (`REGISTRATION_MODE=open`), then continues like ``signIn(email:password:)``.
    public func register(email: String, password: String, name: String) async throws {
        let session = try await api.register(APIRegisterRequest(
            email: email, password: password, name: name, deviceName: options.deviceName, platform: .macos,
            appVersion: options.appVersion, deviceId: nil
        ))
        user = session.user
        try await resolveKeys(for: session.user, deviceId: Codec.objectId(session.deviceId))
    }

    private func signedInUser() async throws -> APIUser {
        do {
            let user = try await api.me()
            self.user = user
            return user
        } catch APIClientError.notSignedIn {
            setState(.signedOut)
            throw SyncError.notSignedIn
        }
    }

    /// After sign-in: no bundle → setup; a grant for this device → open it; else approval.
    private func resolveKeys(for user: APIUser, deviceId: ObjectId) async throws {
        guard user.hasKeys, let bundle = try await api.keyBundle() else { return setState(.needsKeySetup) }
        let device = try await api.deviceKeys()
        if let grant = device.grant, let deviceKey = try keyStore.loadDeviceKey(),
           device.publicKey == deviceKey.publicKeyData.base64URLString {
            let userId = try Codec.objectId(user.id)
            let accountKey: AccountKey
            do {
                accountKey = try DeviceGrant.open(
                    wrap: Codec.bytes(grant.wrap, "device grant"), approverPublicKey: Codec.bytes(grant.approverPublicKey, "grant key"),
                    deviceKey: deviceKey, deviceId: deviceId
                )
            } catch {
                throw SyncError.keysDoNotMatchAccount
            }
            try await finishUnlock(accountKey: accountKey, user: user, deviceId: deviceId, bundle: bundle)
            return
        }
        setState(.needsDeviceApproval)
    }

    /// §4.5 then store MK and start syncing. Nothing is stored when verification fails.
    func finishUnlock(accountKey: AccountKey, user: APIUser, deviceId: ObjectId, bundle: APIKeyBundle) async throws {
        let userId = try Codec.objectId(user.id)
        let identity: IdentityKey
        do {
            identity = try accountKey.verify(bundle: Codec.bundle(bundle), userId: userId)
        } catch {
            throw SyncError.keysDoNotMatchAccount
        }
        try keyStore.saveAccountKey(StoredAccountKey(userId: userId, deviceId: deviceId, accountKey: accountKey))
        let context = AccountContext(
            userId: userId, deviceId: deviceId, email: user.email, name: user.name, accountKey: accountKey, identityKey: identity
        )
        let meta = AccountMeta(userId: user.id, deviceId: deviceId.string, email: user.email, name: user.name, bundle: bundle)
        try await becomeReady(context, meta: meta, cache: openCache(userId: user.id))
    }

    private func becomeReady(_ context: AccountContext, meta: AccountMeta, cache: SyncCache) async throws {
        try cache.saveAccountMeta(meta)
        self.context = context
        let repository = SyncedVaultRepository(context: context, api: api, cache: cache)
        await repository.loadFromCache()
        self.repository = repository
        setState(.ready)
        await repository.start()
    }

    /// One cache per signed-in user: a cache left by another account is wiped first.
    private func openCache(userId: String) throws -> SyncCache {
        if let cache { return cache }
        let opened = try options.cacheDirectory.map { try SyncCache(directory: $0) } ?? SyncCache()
        if let meta = try opened.accountMeta(), meta.userId != userId { try opened.wipe() }
        cache = opened
        return opened
    }

    // MARK: First-run setup (§4.3)

    /// Steps 1–3 in memory: generates MK, the recovery key, the identity key and this device's
    /// key. Show the result, then call ``completeAccountSetup(confirmedGroups:)``.
    public func beginAccountSetup() async throws -> RecoveryKeyConfirmation {
        guard state == .needsKeySetup, let tokens = api.storedTokens() else { throw SyncError.invalidState("not awaiting setup") }
        let deviceKey = try DeviceKey.generate(preferSecureEnclave: options.preferSecureEnclave)
        let setup = try AccountSetup.create(
            userId: Codec.objectId(tokens.userId), deviceId: Codec.objectId(tokens.deviceId), deviceKey: deviceKey
        )
        let groups = AccountSetup.confirmationGroups()
        pendingSetup = (setup, deviceKey, groups)
        return RecoveryKeyConfirmation(recoveryKey: setup.recoveryKey.encoded, groupsToConfirm: groups)
    }

    /// Step 4 check, then 5–6: uploads the bundle (✱), stores the keys and creates the personal
    /// vault. `confirmedGroups` maps each requested group index to what the user typed.
    public func completeAccountSetup(confirmedGroups: [Int: String]) async throws {
        guard let pending = pendingSetup, let tokens = api.storedTokens() else { throw SyncError.invalidState("no setup in progress") }
        let expected = pending.setup.recoveryKey.encoded.split(separator: "-").map(String.init)
        for index in pending.groups {
            let typed = (confirmedGroups[index] ?? "").uppercased().trimmingCharacters(in: .whitespaces)
            guard expected.indices.contains(index), typed == expected[index] else { throw SyncError.recoveryConfirmationMismatch }
        }
        let setup = pending.setup
        let upload = setup.upload
        let body = APIPutKeyBundleRequest(
            identityPublicKey: upload.bundle.identityPublicKey.base64URLString,
            identityPrivateWrap: upload.bundle.identityPrivateWrap.base64URLString,
            recoveryWrap: upload.bundle.recoveryWrap.base64URLString,
            ownerProofHash: upload.bundle.ownerProofHash.base64URLString,
            devicePublicKey: upload.devicePublicKey.base64URLString,
            deviceGrant: Codec.apiDeviceGrant(upload.deviceGrant)
        )
        try keyStore.saveDeviceKey(pending.deviceKey)
        let bundle = try await api.putKeyBundle(body, proof: setup.accountKey.ownerProof)
        pendingSetup = nil
        let deviceId = try Codec.objectId(tokens.deviceId)
        let user = try await signedInUser()
        // The repository creates the personal vault on its first sync (§4.3 step 6), so a
        // setup interrupted here still ends with one.
        try await finishUnlock(accountKey: setup.accountKey, user: user, deviceId: deviceId, bundle: bundle)
    }

    // MARK: Recovery key (§5.4)

    /// "Use recovery key" on a device without keys: opens MK, verifies it and grants this device.
    public func recover(recoveryKey: String) async throws {
        guard state == .needsDeviceApproval, let tokens = api.storedTokens() else { throw SyncError.invalidState("not awaiting approval") }
        guard let bundle = try await api.keyBundle() else { throw SyncError.invalidState("account has no keys") }
        let user = try await signedInUser()
        let deviceKey = try deviceKeyForApproval()
        let userId = try Codec.objectId(tokens.userId)
        let deviceId = try Codec.objectId(tokens.deviceId)
        let result: RecoveryPath.Result
        do {
            result = try RecoveryPath.recover(
                recoveryKeyText: recoveryKey, bundle: Codec.bundle(bundle), userId: userId, deviceId: deviceId, deviceKey: deviceKey
            )
        } catch VaultCryptoError.checksum, VaultCryptoError.invalidInput {
            throw SyncError.recoveryKeyTypo
        } catch {
            throw SyncError.wrongRecoveryKey
        }
        _ = try await api.putDeviceKeys(
            publicKey: deviceKey.publicKeyData.base64URLString, grant: Codec.apiDeviceGrant(result.deviceGrant),
            proof: result.accountKey.ownerProof
        )
        try await finishUnlock(accountKey: result.accountKey, user: user, deviceId: deviceId, bundle: bundle)
    }

    /// `PUT /keys/recovery` ✱: returns the new recovery key to show once. The old key stops working.
    public func rotateRecoveryKey() async throws -> String {
        guard let context else { throw SyncError.locked }
        let rotated = try RecoveryPath.rotate(accountKey: context.accountKey, userId: context.userId)
        try await api.putRecoveryWrap(rotated.recoveryWrap.base64URLString, proof: context.accountKey.ownerProof)
        if let meta = try cache?.accountMeta() {
            var updated = meta
            updated.bundle.recoveryWrap = rotated.recoveryWrap.base64URLString
            try cache?.saveAccountMeta(updated)
        }
        return rotated.recoveryKey.encoded
    }

    /// The device key a not-yet-approved device pairs or recovers with (created once, kept in
    /// the key store so an app restart mid-pairing keeps the same key).
    func deviceKeyForApproval() throws -> DeviceKey {
        if let key = try keyStore.loadDeviceKey() { return key }
        let key = try DeviceKey.generate(preferSecureEnclave: options.preferSecureEnclave)
        try keyStore.saveDeviceKey(key)
        return key
    }

    // MARK: Devices

    public func devices() async throws -> [APIDevice] { try await api.devices() }

    /// Revokes a device (§5.6). UI copy: "This device can no longer sign in. If it may have been
    /// compromised, anything it could read should be treated as exposed." Revoking the current
    /// device signs this Mac out.
    public func revokeDevice(id: String) async throws {
        try await api.deleteDevice(id: id)
        if id == context?.deviceId.string || id == api.storedTokens()?.deviceId {
            try await signOut(force: true)
        }
    }

    // MARK: Sign out (§5.5)

    /// Number of local changes the server has not accepted (warn before signing out).
    public func unsyncedChangeCount() -> Int { (try? cache?.outboxCount()) ?? 0 }

    /// Deletes MK and the device key, clears memory, deletes the cache and the server device.
    /// Throws ``SyncError/unsyncedChanges(_:)`` when the outbox is not empty and `force` is false.
    public func signOut(force: Bool = false) async throws {
        let pending = unsyncedChangeCount()
        if pending > 0, !force { throw SyncError.unsyncedChanges(pending) }
        await repository?.stop()
        repository = nil
        try? await api.logout()
        try keyStore.deleteAll()
        try cache?.wipe()
        cache = nil
        if let directory = options.cacheDirectory { SyncCache.deleteFiles(in: directory) }
        context = nil
        user = nil
        pendingSetup = nil
        setState(.signedOut)
    }
}
