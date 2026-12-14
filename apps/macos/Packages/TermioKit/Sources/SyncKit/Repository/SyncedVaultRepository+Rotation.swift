import APIKit
import Foundation
import TermioCore
import VaultCrypto

extension SyncedVaultRepository {
    // MARK: Rotation (§9.2)

    /// Rotates every vault with `rotationPending` where this user is an active owner or manager
    /// (someone lost access, or ownership passed by succession). Failures are shown on the vault
    /// and retried on the next sync.
    func rotatePendingVaults() async throws {
        for (vault, runtime) in runtimes where !runtime.removed && runtime.isActiveGranter && runtime.info.rotationPending {
            do {
                try await rotateKeys(of: vault)
            } catch let error as SyncError {
                setPhase(vault, .error(error.localizedDescription))
            }
        }
    }

    /// Manager+: re-seals every live item under a new vault key and grants every active member
    /// (this user included) to the key in this user's pin for them (TOFU when there is none).
    /// Members whose key changed get no grant and go back to `pending` (`pendingUserIds`), except
    /// the owner (never parked) and, for a manager's rotation, other managers (only the owner may
    /// park them): then the rotation stops with `securityKeyChanged`. Retries from a fresh sync on
    /// `409`.
    public func rotateKeys(of vault: VaultID) async throws {
        for _ in 0..<4 {
            try await refreshVaultInfo(vault)
            try await pull(vault)
            try await pushOutbox()
            let runtime = try requireManager(vault)
            guard let current = runtime.currentKey, current.keyVersion == runtime.info.keyVersion else {
                throw SyncError.vaultKeyUnavailable(vault)
            }
            setPhase(vault, .rotating)
            let records = try cache.items(vaultId: vault.rawValue).filter { !$0.deleted }
            let live = try records.map { record -> SealedItem in
                guard let id = ItemID(string: record.itemId), let blob = record.blob else {
                    throw SyncError.malformedServerData("cached item")
                }
                return SealedItem(id: Codec.itemId(id), keyVersion: record.keyVersion, blob: blob)
            }
            let request: (body: APIRotateVaultRequest, key: VaultKey)
            do {
                request = try await rotationRequest(
                    vault: vault, current: current, records: records, live: live, asOwner: runtime.isOwner
                )
            } catch let error as SyncError {
                setPhase(vault, .error(error.localizedDescription))
                throw error
            }
            do {
                _ = try await api.rotateVault(vaultId: vault.rawValue, request.body, proof: context.accountKey.ownerProof)
            } catch let error as APIError where [.versionConflict, .rotationMismatch, .keyVersionMismatch].contains(error.code) {
                continue
            }
            runtimes[vault]?.keys[request.key.keyVersion] = request.key
            try await refreshVaultInfo(vault)
            try await pull(vault)
            setPhase(vault, .synced)
            return
        }
        setPhase(vault, .error("Rotation failed"))
        throw SyncError.rotationFailed
    }

    private func rotationRequest(
        vault: VaultID, current: VaultKey, records: [ItemRecord], live: [SealedItem], asOwner: Bool
    ) async throws -> (body: APIRotateVaultRequest, key: VaultKey) {
        let objectId = try Codec.vaultObjectId(vault)
        let active = try await api.members(vaultId: vault.rawValue).filter { $0.state == .active }
        var recipients: [VaultRotation.Recipient] = []
        var pendingUserIds: [String] = []
        for member in active {
            if case let .usable(key) = try await subjectKey(for: member, vaultId: vault.rawValue) {
                try recipients.append(VaultRotation.Recipient(userId: Codec.objectId(member.userId), publicKey: key))
            } else if member.role == .owner || (member.role == .manager && !asOwner) {
                // The owner is never parked, and only the owner may park a manager.
                throw SyncError.securityKeyChanged(userId: member.userId)
            } else {
                pendingUserIds.append(member.userId)
            }
        }
        let result = try VaultRotation.rotate(
            vaultId: objectId, current: current, liveItems: live, recipients: recipients,
            owner: context.identityKey, ownerId: context.userId
        )
        let items = zip(records, result.items).map { record, sealed in
            APIRotateItem(id: record.itemId, baseRev: record.rev, blob: sealed.blob.base64URLString)
        }
        let body = APIRotateVaultRequest(
            fromKeyVersion: current.keyVersion, keyVersion: result.vaultKey.keyVersion,
            grants: result.grants.map(Codec.apiGrant), pendingUserIds: pendingUserIds, items: items
        )
        return (body, result.vaultKey)
    }

    // MARK: Granting pending members (§6.6)

    /// For every vault where this user is an active owner or manager and no rotation is pending:
    /// grants each `pending` member that has a key bundle the current vault key, to the key in
    /// this user's pin (TOFU when none; members whose key changed are skipped). A `409` (another
    /// granter won, the state moved) resyncs the vault and shows nothing.
    func grantPendingMembers() async throws {
        let candidates = runtimes.filter { _, runtime in
            !runtime.removed && runtime.info.kind == .shared && runtime.isActiveGranter && !runtime.info.rotationPending
                && runtime.info.pendingCount > 0 && runtime.currentKey?.keyVersion == runtime.info.keyVersion
        }
        for vault in candidates.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            try await grantPendingMembers(of: vault)
        }
    }

    private func grantPendingMembers(of vault: VaultID) async throws {
        let objectId = try Codec.vaultObjectId(vault)
        let pending = try await api.members(vaultId: vault.rawValue).filter { $0.state == .pending && $0.identityPublicKey != nil }
        var changed = false
        for member in pending {
            guard let runtime = runtimes[vault], runtime.isActiveGranter, !runtime.info.rotationPending,
                  let key = runtime.currentKey, key.keyVersion == runtime.info.keyVersion else { return }
            guard case let .usable(publicKey) = try await subjectKey(for: member, vaultId: vault.rawValue) else { continue }
            let grant = try VaultGrant.create(
                vaultKey: key, vaultId: objectId, granter: context.identityKey, granterId: context.userId,
                memberId: Codec.objectId(member.userId), memberPublicKey: publicKey
            )
            do {
                _ = try await api.grantMember(
                    vaultId: vault.rawValue, userId: member.userId, grant: Codec.apiGrant(grant), proof: context.accountKey.ownerProof
                )
                changed = true
            } catch let error as APIError
                where [.memberState, .keyVersionMismatch, .rotationPending, .keysNotSetUp, .notFound].contains(error.code) {
                changed = true
                break
            }
        }
        if changed { try await refreshVaultInfo(vault) }
    }
}
