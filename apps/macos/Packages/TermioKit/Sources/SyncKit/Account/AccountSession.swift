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
    /// "Sign in with Copera". Keys and cache may still be on this Mac (the grant died or was
    /// revoked): signing in again as the same member resumes without pairing.
    case signedOut
    /// Someone else signed in, and the member before them left changes the server does not have:
    /// ``AccountSession/pendingSwitch``. Nothing of theirs was touched. Show its message with
    /// "Continue" (``AccountSession/continueSwitch()``) and "Cancel" (``AccountSession/cancelSwitch()``).
    case needsSwitchConfirmation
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
        /// Pairing/verification polling interval (SSE also wakes the flows).
        public var pollInterval: Duration

        public init(
            cacheDirectory: URL? = SyncCache.defaultDirectory(), deviceName: String = APIBindDeviceRequest.defaultDeviceName(),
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
    /// The signed-in member (from `GET /session`, or the cache when launched offline).
    public private(set) var user: APISession?
    /// In ``AccountState/needsSwitchConfirmation``.
    public private(set) var pendingSwitch: AccountSwitch?
    /// This grant's member and device, once known.
    private(set) var binding: DeviceBinding?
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
    /// bundle) → identity key → repository, offline when the keychain and the cache hold
    /// everything and the sign-in is known to be the cached member's. Otherwise the online path of ``signIn(openURL:)`` without the browser.
    public func restore() async throws {
        guard api.isSignedIn else { return setState(.signedOut) }
        if let stored = try keyStore.loadAccountKey() {
            let cache = try openCache()
            if try !cache.isSignInUnchecked(), let meta = try cache.accountMeta(), meta.userId == stored.userId.string,
               meta.deviceId == stored.deviceId.string {
                let identity: IdentityKey
                do {
                    identity = try stored.accountKey.verify(bundle: Codec.bundle(meta.bundle), userId: stored.userId)
                } catch {
                    throw SyncError.keysDoNotMatchAccount
                }
                // Offline launch: the member as last seen.
                user = meta.session
                binding = DeviceBinding(userId: stored.userId, deviceId: stored.deviceId)
                let context = AccountContext(
                    userId: stored.userId, deviceId: stored.deviceId, email: meta.email, name: meta.name,
                    accountKey: stored.accountKey, identityKey: identity
                )
                try await becomeReady(context, meta: meta, cache: cache)
                return
            }
        }
        try await establish()
    }

    // MARK: Sign in

    /// "Sign in with Copera": the browser flow (`openURL` opens the authorize page), then
    /// `GET /session` → `POST /devices` → `needsKeySetup` / `needsDeviceApproval` / `ready`.
    /// The member and workspace are chosen on Copera's consent page.
    public func signIn(openURL: @escaping @Sendable (URL) async -> Bool) async throws {
        guard state == .signedOut else { throw SyncError.invalidState("already signed in") }
        try openCache().setSignInUnchecked(true)
        try await api.signIn(openURL: openURL)
        try await establish()
    }

    /// DEBUG / automation: like ``signIn(openURL:)`` with tokens minted elsewhere.
    public func signIn(accessToken: String, refreshToken: String) async throws {
        guard state == .signedOut else { throw SyncError.invalidState("already signed in") }
        try openCache().setSignInUnchecked(true)
        try api.adoptTokens(accessToken: accessToken, refreshToken: refreshToken)
        try await establish()
    }

    /// "Continue": deletes the keys and the cache of the member before, unsynced changes included,
    /// and goes on signing in. Without a connection nothing is deleted, and the question stays.
    public func continueSwitch() async throws {
        guard state == .needsSwitchConfirmation, let pendingSwitch else { throw SyncError.invalidState("nothing to confirm") }
        do {
            try await establish(confirmed: pendingSwitch)
        } catch {
            // They are gone. What failed came after, and signing in again goes on from there.
            if self.pendingSwitch == nil, state == .needsSwitchConfirmation { setState(.signedOut) }
            throw error
        }
    }

    /// "Cancel": ends the new sign-in. The keys, the cache and the changes of the member before
    /// stay, and they go on when they sign in again.
    public func cancelSwitch() async throws {
        guard state == .needsSwitchConfirmation else { throw SyncError.invalidState("nothing to cancel") }
        await api.signOut()
        pendingSwitch = nil
        setState(.signedOut)
    }

    /// Who the grant belongs to, then bind it to this Mac's device. The keys and the cache of
    /// another member are deleted, after a question when that loses changes; the same member keeps
    /// them (and its device id, so the server re-binds the device that already holds a key grant).
    /// - Parameter confirmed: what the user agreed to delete.
    private func establish(confirmed: AccountSwitch? = nil) async throws {
        let session = try await currentSession()
        let userId = try Codec.objectId(session.userId)
        let cache = try openCache()
        var stored = try keyStore.loadAccountKey()
        let account = try cache.accountMeta()
        if let owner = account?.userId ?? stored?.userId.string, owner != session.userId {
            let change = try AccountSwitch(
                email: account?.email, workspaceName: account?.workspaceName, unsyncedChanges: cache.unsentCount()
            )
            if change.unsyncedChanges > 0, change != confirmed {
                pendingSwitch = change
                return setState(.needsSwitchConfirmation)
            }
            try keyStore.deleteAll()
            try cache.wipe()
            stored = nil
            pendingSwitch = nil
        } else if let other = stored, other.userId != userId {
            try keyStore.deleteAll()
            stored = nil
        }
        let deviceId: ObjectId
        if let bound = session.deviceId {
            deviceId = try Codec.objectId(bound)
        } else {
            let cachedDevice = try cache.accountMeta()?.deviceId
            let hint = stored?.deviceId.string ?? cachedDevice
            let device = try await api.bindDevice(APIBindDeviceRequest(
                name: options.deviceName, platform: .macos, appVersion: options.appVersion, deviceId: hint
            ))
            deviceId = try Codec.objectId(device.id)
        }
        try cache.setSignInUnchecked(false)
        var bound = session
        bound.deviceId = deviceId.string
        user = bound
        binding = DeviceBinding(userId: userId, deviceId: deviceId)
        try await resolveKeys(for: bound, deviceId: deviceId)
    }

    /// `GET /session`; a dead grant moves to `.signedOut`.
    func currentSession() async throws -> APISession {
        do {
            return try await api.currentSession()
        } catch APIClientError.notSignedIn {
            await grantRevoked()
            throw SyncError.notSignedIn
        }
    }

    /// After sign-in: no bundle → setup; MK of this device in the keychain, or a grant for this
    /// device → open it; else approval.
    private func resolveKeys(for user: APISession, deviceId: ObjectId) async throws {
        guard user.hasKeys, let bundle = try await api.keyBundle() else { return setState(.needsKeySetup) }
        let userId = try Codec.objectId(user.userId)
        if let stored = try keyStore.loadAccountKey(), stored.userId == userId, stored.deviceId == deviceId {
            try await finishUnlock(accountKey: stored.accountKey, user: user, deviceId: deviceId, bundle: bundle)
            return
        }
        let device = try await api.deviceKeys()
        if let grant = device.grant, let deviceKey = try keyStore.loadDeviceKey(),
           device.publicKey == deviceKey.publicKeyData.base64URLString {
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
    func finishUnlock(accountKey: AccountKey, user: APISession, deviceId: ObjectId, bundle: APIKeyBundle) async throws {
        let userId = try Codec.objectId(user.userId)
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
        let meta = AccountMeta(
            userId: user.userId, deviceId: deviceId.string, email: user.email, name: user.name,
            workspaceId: user.workspaceId, workspaceName: user.workspaceName, bundle: bundle
        )
        var unlocked = user
        unlocked.hasKeys = true
        unlocked.deviceId = deviceId.string
        self.user = unlocked
        try await becomeReady(context, meta: meta, cache: openCache())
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

    /// It holds one member at a time: ``establish(confirmed:)`` empties what another one left.
    private func openCache() throws -> SyncCache {
        let opened = try cache ?? options.cacheDirectory.map { try SyncCache(directory: $0) } ?? SyncCache()
        cache = opened
        return opened
    }

    // MARK: First-run setup (§4.3)

    /// Steps 1–3 in memory: generates MK, the recovery key, the identity key and this device's
    /// key. Show the result, then call ``completeAccountSetup(confirmedGroups:)``.
    public func beginAccountSetup() async throws -> RecoveryKeyConfirmation {
        guard state == .needsKeySetup, let binding else { throw SyncError.invalidState("not awaiting setup") }
        let deviceKey = try DeviceKey.generate(preferSecureEnclave: options.preferSecureEnclave)
        let setup = try AccountSetup.create(userId: binding.userId, deviceId: binding.deviceId, deviceKey: deviceKey)
        let groups = AccountSetup.confirmationGroups()
        pendingSetup = (setup, deviceKey, groups)
        return RecoveryKeyConfirmation(recoveryKey: setup.recoveryKey.encoded, groupsToConfirm: groups)
    }

    /// Step 4 check, then 5–6: uploads the bundle (✱), stores the keys and creates the personal
    /// vault. `confirmedGroups` maps each requested group index to what the user typed.
    public func completeAccountSetup(confirmedGroups: [Int: String]) async throws {
        guard let pending = pendingSetup, let binding, var user else { throw SyncError.invalidState("no setup in progress") }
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
        // Kept before the upload: if the answer is lost, the grant on the server still opens with it.
        try keyStore.saveDeviceKey(pending.deviceKey)
        let bundle: APIKeyBundle
        do {
            bundle = try await api.putKeyBundle(body, proof: setup.accountKey.ownerProof)
        } catch let error as APIError where error.code == .keysExist {
            // Another device was faster, or this is a second try after a lost answer. The device
            // key tells which.
            user.hasKeys = true
            try await resolveKeys(for: user, deviceId: binding.deviceId)
            pendingSetup = nil
            if state == .ready { return }
            throw error
        }
        pendingSetup = nil
        // The repository creates the personal vault on its first sync (§4.3 step 6), so a
        // setup interrupted here still ends with one.
        try await finishUnlock(accountKey: setup.accountKey, user: user, deviceId: binding.deviceId, bundle: bundle)
    }

    // MARK: Recovery key (§5.4)

    /// "Use recovery key" on a device without keys: opens MK, verifies it and grants this device.
    public func recover(recoveryKey: String) async throws {
        guard state == .needsDeviceApproval, let binding else { throw SyncError.invalidState("not awaiting approval") }
        guard let bundle = try await api.keyBundle() else { throw SyncError.invalidState("account has no keys") }
        let user = try await currentSession()
        let deviceKey = try deviceKeyForApproval()
        let userId = binding.userId
        let deviceId = binding.deviceId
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

    /// A new recovery key, to show once; the old one stops working. When no answer came it is
    /// returned not confirmed: say "We could not confirm the change. Keep both your previous
    /// recovery key and this one until this app confirms which one works.", and later
    /// ``SyncedVaultRepository/recoveryKeyNotice()`` says which key works.
    public func rotateRecoveryKey() async throws -> RecoveryKeyChange {
        guard let repository else { throw SyncError.locked }
        return try await repository.rotateRecoveryKey()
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
        if id == context?.deviceId.string || id == binding?.deviceId.string {
            try await signOut(force: true)
        }
    }

    // MARK: Sign out (§5.5)

    /// Number of local changes the server has not accepted (warn before signing out).
    public func unsyncedChangeCount() -> Int { (try? cache?.unsentCount()) ?? 0 }

    /// Unbinds the server device and revokes the grant (best effort), deletes MK and the device
    /// key, clears memory and deletes the cache. Throws ``SyncError/unsyncedChanges(_:)`` when
    /// the outbox is not empty and `force` is false.
    public func signOut(force: Bool = false) async throws {
        let pending = unsyncedChangeCount()
        if pending > 0, !force { throw SyncError.unsyncedChanges(pending) }
        await repository?.stop()
        repository = nil
        await api.signOut()
        try keyStore.deleteAll()
        try cache?.wipe()
        cache = nil
        if let directory = options.cacheDirectory { SyncCache.deleteFiles(in: directory) }
        context = nil
        user = nil
        binding = nil
        pendingSetup = nil
        pendingSwitch = nil
        setState(.signedOut)
    }

    /// Copera rejected the refresh token (app revoked, device removed elsewhere, grant expired):
    /// stop syncing and show sign-in. Keys and cache stay, so signing in again as the same
    /// member resumes without pairing.
    public func grantRevoked() async {
        await repository?.stop()
        repository = nil
        context = nil
        binding = nil
        pendingSetup = nil
        pendingSwitch = nil
        setState(.signedOut)
    }
}

/// The member and device of the current grant.
struct DeviceBinding: Sendable, Equatable {
    let userId: ObjectId
    let deviceId: ObjectId
}
