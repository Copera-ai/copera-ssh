import APIKit
import Foundation
import TermioCore
import VaultCrypto

extension SyncedVaultRepository {
    // MARK: Vaults (`docs/api-sharing.md`)

    /// §6.3: a new shared vault owned by this user (✱).
    public func createSharedVault(name: String) async throws -> Vault {
        let info = try await exclusively {
            let info = try await createVault(name: name, kind: .shared)
            try await refreshVaults()
            return info
        }
        guard let vault = Codec.vault(info) else { throw SyncError.malformedServerData("vault id") }
        return vault
    }

    /// Manager+.
    public func renameVault(_ vault: VaultID, to name: String) async throws {
        _ = try requireManager(vault)
        try await exclusively {
            _ = try await api.renameVault(id: vault.rawValue, name: name)
            try await refreshVaults()
        }
    }

    /// Owner only (✱): deletes the vault with its access, members, grants and items.
    /// Changes of this user that were not sent stay, to be copied.
    public func deleteVault(_ vault: VaultID) async throws {
        let runtime = try requireManager(vault)
        guard runtime.isOwner else { throw SyncError.notManager(vault) }
        try await exclusively {
            try await api.deleteVault(id: vault.rawValue, proof: context.accountKey.ownerProof)
            try markRemoved(vault)
        }
    }

    /// Owner only (✱, §9.5): `userId` must be an active member. This user stays as a manager.
    public func transferOwnership(of vault: VaultID, to userId: String) async throws {
        let runtime = try requireManager(vault)
        guard runtime.isOwner else { throw SyncError.notManager(vault) }
        try await exclusively {
            _ = try await api.transferOwnership(vaultId: vault.rawValue, to: userId, proof: context.accountKey.ownerProof)
            try await refreshVaults()
        }
        notifyChange(vault)
    }

    // MARK: Role helpers

    /// This user's effective role, from the cached vault info; nil for an unknown vault.
    public func role(in vault: VaultID) -> APIRole? {
        guard let runtime = runtimes[vault], !runtime.removed else { return nil }
        return runtime.info.me.role
    }

    public func memberState(in vault: VaultID) -> APIMemberState? {
        guard let runtime = runtimes[vault], !runtime.removed else { return nil }
        return runtime.info.me.state
    }

    /// The vault exists here and this user is an active owner or manager.
    @discardableResult
    func requireManager(_ vault: VaultID) throws -> VaultRuntime {
        guard let runtime = runtimes[vault], !runtime.removed else { throw VaultRepositoryError.vaultNotFound(vault) }
        guard runtime.isActiveGranter else { throw SyncError.notManager(vault) }
        return runtime
    }

    // MARK: Members and access

    /// Members (owner first) with the state of this user's pin about each (§7.5).
    public func members(of vault: VaultID) async throws -> [VaultMemberInfo] {
        guard let runtime = runtimes[vault], !runtime.removed else { throw VaultRepositoryError.vaultNotFound(vault) }
        return try await api.members(vaultId: vault.rawValue).map { try describe($0, vaultId: runtime.info.id) }
    }

    public func access(of vault: VaultID) async throws -> [APIAccessEntry] {
        try await api.access(vaultId: vault.rawValue)
    }

    /// Adds a person or team (✱), then syncs, which grants the new pending members right away
    /// when they have keys.
    public func addAccess(_ principalType: APIPrincipalType, id principalId: String, role: APIRole, to vault: VaultID) async throws {
        try requireManager(vault)
        _ = try await api.putAccess(
            vaultId: vault.rawValue, APIPutAccessRequest(principalType: principalType, principalId: principalId, role: role),
            proof: context.accountKey.ownerProof
        )
        try await syncAfterSharingChange()
    }

    /// Changes an entry's role (✱).
    public func changeAccess(_ principalType: APIPrincipalType, id principalId: String, role: APIRole, in vault: VaultID) async throws {
        try requireManager(vault)
        _ = try await api.updateAccess(
            vaultId: vault.rawValue, principalType: principalType, principalId: principalId, role: role,
            proof: context.accountKey.ownerProof
        )
        try await syncAfterSharingChange()
    }

    /// Removes an entry, then syncs: the server set `rotationPending` if someone lost access, so
    /// the keys rotate (§9). UI copy: "<name> will lose access to new changes. They may have kept
    /// copies of passwords and keys they could already see — rotate those credentials on your
    /// servers."
    public func removeAccess(_ principalType: APIPrincipalType, id principalId: String, from vault: VaultID) async throws {
        try requireManager(vault)
        try await api.deleteAccess(vaultId: vault.rawValue, principalType: principalType, principalId: principalId)
        try await syncAfterSharingChange()
    }

    /// Leaves a shared vault (also a pending one, declining it). `TEAM_MEMBER` (with `teamIds`)
    /// and `OWNER_CANNOT_LEAVE` come through as the server's ``APIError``.
    public func leave(_ vault: VaultID) async throws {
        try await exclusively {
            try await api.leaveVault(vaultId: vault.rawValue)
            try markRemoved(vault)
        }
    }

    /// Runs the sync rounds a sharing change needs (refresh, rotation, grants).
    func syncAfterSharingChange() async throws {
        if engine.running {
            await syncNow()
            return
        }
        try await exclusively {
            try await refreshVaults()
            try await rotatePendingVaults()
            try await grantPendingMembers()
        }
    }

    /// Work that waits for a running round, and that the next one waits for.
    private func exclusively<T>(_ work: () async throws -> T) async throws -> T {
        await acquireNetwork()
        defer { releaseNetwork() }
        return try await work()
    }

    // MARK: Directory

    public func directoryMembers(query: String?, cursor: String?) async throws -> APIPage<APIDirectoryMember> {
        try await api.directoryMembers(query: query, cursor: cursor, limit: nil)
    }

    public func directoryTeams(query: String?, cursor: String?) async throws -> APIPage<APIDirectoryTeam> {
        try await api.directoryTeams(query: query, cursor: cursor, limit: nil)
    }

    // MARK: Verifications (§7, optional)

    public func verifications() async throws -> APIVerifications { try await api.verifications() }

    public func startVerification(with userId: String, in vault: VaultID) async throws -> APIVerification {
        let verification = try await api.createVerification(vaultId: vault.rawValue, userId: userId)
        guard verification.vaultId == vault.rawValue, verification.initiatorId == context.userId.string, verification.responderId == userId else {
            throw SyncError.malformedServerData("verification")
        }
        return verification
    }

    /// "Start over" after a verification failed: a new round of the same one, or a new one with the
    /// same person when that is over.
    public func startVerificationOver(_ failed: APIVerification) async throws -> APIVerification {
        do {
            return try await api.restartVerification(id: failed.id)
        } catch let error as APIError where [.verificationState, .verificationExpired, .notFound].contains(error.code) {
            guard let vault = VaultID(failed.vaultId) else { throw SyncError.malformedServerData("verification") }
            let me = context.userId.string
            return try await startVerification(with: failed.initiatorId == me ? failed.responderId : failed.initiatorId, in: vault)
        }
    }

    /// One flow for both roles; the role follows from `verification.initiatorId`.
    @MainActor
    public func verificationFlow(for verification: APIVerification) -> VerificationFlow {
        VerificationFlow(repository: self, verification: verification, context: context)
    }

    /// After a verification completed: pick up the new pins.
    func membershipChanged() async {
        requestSync(refresh: true)
        await syncNow()
    }
}
