import APIKit
import Foundation
import TermioCore
import VaultCrypto

extension SyncedVaultRepository {
    // MARK: Rotation (§9.2)

    /// Rotates every vault with `rotationPending` where this user is an active owner or manager
    /// (someone lost access, or ownership passed by succession). A failure shows on its vault and is
    /// tried again on the next round; the other vaults go on.
    func rotatePendingVaults() async throws {
        for vault in activeVaults() {
            guard let runtime = runtimes[vault], runtime.isActiveGranter, runtime.info.rotationPending else { continue }
            do {
                try await rotate(vault)
            } catch is SyncError {
            } catch let error as APIError where error.retryAfter == nil {}
        }
    }

    /// Manager+: re-seals every live item under a new vault key and grants every active member
    /// (this user included) to the key in this user's pin for them (TOFU when there is none).
    /// Members whose key changed get no grant and go back to `pending` (`pendingUserIds`), except
    /// the owner (never parked) and, for a manager's rotation, other managers (only the owner may
    /// park them): then the rotation stops with `securityKeyChanged`. Retries from a fresh sync on
    /// `409`.
    public func rotateKeys(of vault: VaultID) async throws {
        await acquireNetwork()
        defer { releaseNetwork() }
        try requireManager(vault)
        try await rotate(vault)
    }

    private func rotate(_ vault: VaultID) async throws {
        // Whatever ended the try: another manager may finish the rotation.
        defer { if runtimes[vault]?.phase == .rotating { setPhase(vault, .syncing) } }
        do {
            for _ in 0..<4 where try await tryRotate(vault) {
                switch runtimes[vault]?.phase {
                case .rotating, .syncing: setPhase(vault, .synced)
                default: break // What the new grant or the pull had to say.
                }
                return
            }
            throw SyncError.rotationFailed
        } catch is VaultCryptoError {
            showFailure(.error(SyncError.rotationFailed.localizedDescription), of: vault)
            throw SyncError.rotationFailed
        } catch let error as SyncError {
            showFailure(.error(error.localizedDescription), of: vault)
            throw error
        } catch let error as APIError where error.retryAfter == nil {
            showFailure(.error(error.message), of: vault)
            throw error
        }
    }

    /// One try from a fresh sync. False when the vault changed under it.
    private func tryRotate(_ vault: VaultID) async throws -> Bool {
        try await refreshVaultInfo(vault)
        try await pull(vault)
        try await pushOutbox()
        let runtime = try requireManager(vault)
        guard runtime.hasCurrentKey, !runtime.phase.isBlocked, let current = runtime.currentKey else {
            throw SyncError.vaultKeyUnavailable(vault)
        }
        setPhase(vault, .rotating)
        let (recipients, parked) = try await rotationRecipients(vault, asOwner: runtime.isOwner)
        let body = try rotationRequest(runtime, current: current, recipients: recipients, parked: parked)
        do {
            _ = try await api.rotateVault(vaultId: vault.rawValue, body, proof: context.accountKey.ownerProof)
        } catch let error as APIError where error.code == .versionConflict || error.code == .keyVersionMismatch {
            return false
        } catch let error as APIError where error.code == .rotationMismatch {
            try readAgain(vault) // The list must cover every live item.
            return false
        }
        try await refreshVaultInfo(vault)
        try await pull(vault)
        return true
    }

    /// The next pull starts from the beginning. What is cached stays meanwhile.
    private func readAgain(_ vault: VaultID) throws {
        guard var runtime = runtimes[vault] else { return }
        runtime.cursor = 0
        try cache.saveVault(record(of: runtime))
        runtimes[vault] = runtime
    }

    private func rotationRecipients(
        _ vault: VaultID, asOwner: Bool
    ) async throws -> (recipients: [VaultRotation.Recipient], parked: [String]) {
        var recipients: [VaultRotation.Recipient] = []
        var parked: [String] = []
        for member in try await api.members(vaultId: vault.rawValue) where member.state == .active {
            if case let .usable(key) = try await subjectKey(for: member, vaultId: vault.rawValue) {
                try recipients.append(VaultRotation.Recipient(userId: Codec.objectId(member.userId), publicKey: key))
            } else if member.role == .owner || (member.role == .manager && !asOwner) {
                // The owner is never parked, and only the owner may park a manager.
                throw SyncError.securityKeyChanged(userId: member.userId)
            } else {
                parked.append(member.userId)
            }
        }
        return (recipients, parked)
    }

    /// Covers every live item. What the key opens is sealed again, whatever it says; the rest is
    /// carried with the blob it has: neither may keep a removed member's key in use (§9.2).
    private func rotationRequest(
        _ runtime: VaultRuntime, current: VaultKey, recipients: [VaultRotation.Recipient], parked: [String]
    ) throws -> APIRotateVaultRequest {
        let records = try cache.items(vaultId: runtime.info.id).filter { !$0.deleted }
        let live = records.compactMap { record -> SealedItem? in
            guard record.keyVersion == current.keyVersion, let itemId = ItemID(string: record.itemId), let blob = record.blob else { return nil }
            let version = SealedVersion(keyVersion: record.keyVersion, blob: blob)
            guard ItemCodec.openBytes(version, itemId: itemId, vaultId: runtime.id, keys: runtime.keys) != nil else { return nil }
            return SealedItem(id: Codec.itemId(itemId), keyVersion: record.keyVersion, blob: blob)
        }
        let result = try VaultRotation.rotate(
            vaultId: Codec.vaultObjectId(runtime.id), current: current, liveItems: live, recipients: recipients,
            owner: context.identityKey, ownerId: context.userId
        )
        var resealed: [String: Data] = [:]
        for (old, new) in zip(live, result.items) { resealed[old.id.string] = new.blob }
        let items = records.map { record in
            APIRotateItem(id: record.itemId, baseRev: record.rev, blob: (resealed[record.itemId] ?? record.blob ?? Data()).base64URLString)
        }
        return APIRotateVaultRequest(
            fromKeyVersion: current.keyVersion, keyVersion: result.vaultKey.keyVersion,
            grants: result.grants.map(Codec.apiGrant), pendingUserIds: parked, items: items
        )
    }

    // MARK: Granting pending members (§6.6)

    /// For every vault where this user is an active owner or manager and no rotation is pending:
    /// grants each `pending` member that has a key bundle the current vault key, to the key in
    /// this user's pin (TOFU when none; members whose key changed are skipped). A failure shows on
    /// its vault; the other vaults go on.
    func grantPendingMembers() async throws {
        for vault in activeVaults() {
            guard let runtime = runtimes[vault], runtime.isActiveGranter, runtime.hasCurrentKey, runtime.info.kind == .shared,
                  !runtime.info.rotationPending, runtime.info.pendingCount > 0 else { continue }
            do {
                if try await grantPendingMembers(of: vault) { try await refreshVaultInfo(vault) }
            } catch let error as APIError where error.retryAfter == nil {
                showFailure(.error(error.message), of: vault)
            }
        }
    }

    /// True when the vault has to be fetched again.
    private func grantPendingMembers(of vault: VaultID) async throws -> Bool {
        var changed = false
        for member in try await api.members(vaultId: vault.rawValue) where member.state == .pending && member.identityPublicKey != nil {
            guard case let .usable(publicKey) = try await subjectKey(for: member, vaultId: vault.rawValue) else { continue }
            guard let key = runtimes[vault]?.currentKey else { return true }
            let grant = try VaultGrant.create(
                vaultKey: key, vaultId: Codec.vaultObjectId(vault), granter: context.identityKey, granterId: context.userId,
                memberId: Codec.objectId(member.userId), memberPublicKey: publicKey
            )
            do {
                _ = try await api.grantMember(
                    vaultId: vault.rawValue, userId: member.userId, grant: Codec.apiGrant(grant), proof: context.accountKey.ownerProof
                )
            } catch let error as APIError where error.code == .keyVersionMismatch || error.code == .rotationPending {
                return true // The key of every other grant is old too.
            } catch let error as APIError where [.memberState, .keysNotSetUp, .notFound].contains(error.code) {
                // Someone else granted them, or they left.
            }
            changed = true
        }
        return changed
    }
}
