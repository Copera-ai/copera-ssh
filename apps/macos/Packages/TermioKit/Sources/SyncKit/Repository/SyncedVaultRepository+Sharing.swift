import APIKit
import Foundation
import TermioCore
import VaultCrypto

extension SyncedVaultRepository {
    // MARK: Vaults

    /// §6.3: a new shared vault owned by this user (✱).
    public func createSharedVault(name: String) async throws -> Vault {
        let setup = try VaultSetup.create(owner: context.identityKey, ownerId: context.userId)
        let info = try await api.createVault(
            APICreateVaultRequest(id: setup.vaultId.string, name: name, kind: .shared, grant: Codec.apiGrant(setup.grant)),
            proof: context.accountKey.ownerProof
        )
        try await refreshVaults()
        guard let vault = Codec.vault(info) else { throw SyncError.malformedServerData("vault id") }
        return vault
    }

    public func renameVault(_ vault: VaultID, to name: String) async throws {
        _ = try await api.renameVault(id: vault.rawValue, name: name)
        try await refreshVaults()
    }

    /// Owner only (✱): deletes the vault with its members, grants and items.
    public func deleteVault(_ vault: VaultID) async throws {
        _ = try requireOwner(vault)
        try await api.deleteVault(id: vault.rawValue, proof: context.accountKey.ownerProof)
        try cache.deleteVault(vault.rawValue)
        runtimes[vault] = nil
        notifyChange(nil)
    }

    // MARK: Members

    /// Members with the state of their security key (§7.5): the owner compares each member's
    /// `memberPin` with the published key; a member compares its `ownerPin` with the owner's.
    public func members(of vault: VaultID) async throws -> [VaultMemberInfo] {
        guard let runtime = runtimes[vault] else { throw VaultRepositoryError.vaultNotFound(vault) }
        let objectId = try Codec.vaultObjectId(vault)
        let members = try await api.members(vaultId: vault.rawValue)
        return members.map { member in
            var status = VaultMemberInfo.KeyStatus.unverified
            if member.userId == context.userId.string {
                status = .me
            } else if let published = member.identityPublicKey.flatMap({ Data(base64URL: $0) }) {
                let pin = runtime.isOwner ? member.memberPin : (member.userId == runtime.info.ownerId ? runtime.info.me.ownerPin : nil)
                if let pin, let pinData = Data(base64URL: pin), let subject = try? ObjectId(member.userId),
                   let pinned = try? Pin.open(pinData, accountKey: context.accountKey, vaultId: objectId, subjectUserId: subject) {
                    status = Pin.status(pinnedPublicKey: pinned, publishedPublicKey: published) == .matches ? .verified : .keyChanged
                }
            }
            return VaultMemberInfo(userId: member.userId, email: member.email, name: member.name, role: member.role, keyStatus: status)
        }
    }

    public func setRole(_ role: APIRole, for userId: String, in vault: VaultID) async throws {
        _ = try requireOwner(vault)
        _ = try await api.setRole(vaultId: vault.rawValue, userId: userId, role: role)
    }

    /// Removes a member, then rotates the vault key (§9). UI copy: "<name> will lose access to new
    /// changes. They may have kept copies of passwords and keys they could already see — rotate
    /// those credentials on your servers."
    public func removeMember(_ userId: String, from vault: VaultID) async throws {
        _ = try requireOwner(vault)
        try await api.removeMember(vaultId: vault.rawValue, userId: userId)
        try await rotateKeys(of: vault)
    }

    /// Leaves a shared vault (non-owner). The owner's app rotates on its next sync.
    public func leave(_ vault: VaultID) async throws {
        try await api.leaveVault(vaultId: vault.rawValue)
        markRemoved(vault)
        notifyChange(nil)
    }

    // MARK: Invitations

    /// Step 1 of §7 (owner of a shared vault).
    public func invite(email: String, role: APIRole, to vault: VaultID) async throws -> APIInvitation {
        _ = try requireOwner(vault)
        return try await api.createInvite(vaultId: vault.rawValue, email: email, role: role)
    }

    public func invitations() async throws -> APIInvites { try await api.invites() }

    /// Owner: withdraws an open invitation (no flow needed). Returns it as `cancelled`.
    @discardableResult
    public func cancelInvitation(_ invitation: APIInvitation) async throws -> APIInvitation {
        try await api.cancelInvite(id: invitation.id)
    }

    /// The owner side of an invitation round (show code, "Codes match", "Codes don't match").
    @MainActor
    public func ownerInvitationFlow(for invitation: APIInvitation) -> OwnerInvitationFlow {
        OwnerInvitationFlow(repository: self, invitation: invitation)
    }

    /// The invitee side (accept, show code, "Codes match", "Codes don't match", decline).
    @MainActor
    public func inviteeInvitationFlow(for invitation: APIInvitation) -> InviteeInvitationFlow {
        InviteeInvitationFlow(repository: self, invitation: invitation)
    }

    func requireOwner(_ vault: VaultID) throws -> VaultRuntime {
        guard let runtime = runtimes[vault], !runtime.removed else { throw VaultRepositoryError.vaultNotFound(vault) }
        guard runtime.isOwner else { throw SyncError.notOwner(vault) }
        return runtime
    }

    // MARK: Rotation (§9.2)

    /// Rotates every owned vault whose `rotationPending` is set (a member left or a removal's
    /// rotation did not land). Failures are shown on the vault and retried on the next sync.
    func rotatePendingVaults() async throws {
        for (vault, runtime) in runtimes where !runtime.removed && runtime.isOwner && runtime.info.rotationPending {
            do {
                try await rotateKeys(of: vault)
            } catch let error as SyncError {
                setPhase(vault, .error(String(describing: error)))
            }
        }
    }

    /// Re-seals every live item under a new vault key and re-grants every remaining member (the
    /// owner included) to the key in the owner's `memberPin`. Retries from a fresh sync on `409`.
    public func rotateKeys(of vault: VaultID, removing removeUserIds: [String] = []) async throws {
        for _ in 0..<4 {
            try await refreshVaultInfo(vault)
            try await pull(vault)
            try await pushOutbox()
            let runtime = try requireOwner(vault)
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
            let request = try await rotationRequest(
                vault: vault, runtime: runtime, current: current, records: records, live: live, removing: removeUserIds
            )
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

    // swiftlint:disable:next function_parameter_count
    private func rotationRequest(
        vault: VaultID, runtime: VaultRuntime, current: VaultKey, records: [ItemRecord], live: [SealedItem], removing: [String]
    ) async throws -> (body: APIRotateVaultRequest, key: VaultKey) {
        let objectId = try Codec.vaultObjectId(vault)
        let members = try await api.members(vaultId: vault.rawValue).filter { !removing.contains($0.userId) }
        let recipients = try members.map { member -> VaultRotation.Recipient in
            if member.userId == context.userId.string {
                return VaultRotation.Recipient(userId: context.userId, publicKey: context.identityKey.publicKeyData)
            }
            guard let pin = member.memberPin.flatMap({ Data(base64URL: $0) }) else {
                throw SyncError.memberNotVerified(userId: member.userId)
            }
            return try VaultRotation.Recipient.pinned(
                userId: Codec.objectId(member.userId), memberPin: pin, accountKey: context.accountKey, vaultId: objectId
            )
        }
        let result = try VaultRotation.rotate(
            vaultId: objectId, current: current, liveItems: live, recipients: recipients,
            owner: context.identityKey, ownerId: context.userId
        )
        let items = zip(records, result.items).map { record, sealed in
            APIRotateItem(id: record.itemId, baseRev: record.rev, blob: sealed.blob.base64URLString)
        }
        let body = APIRotateVaultRequest(
            fromKeyVersion: current.keyVersion, keyVersion: result.vaultKey.keyVersion, removeUserIds: removing,
            grants: result.grants.map(Codec.apiGrant), items: items
        )
        return (body, result.vaultKey)
    }

    // MARK: Invitation support

    func invitationContext() -> AccountContext { context }

    /// After the owner granted or the invitee pinned: pick up the membership.
    func membershipChanged() async {
        requestSync(refresh: true)
        await syncNow()
    }
}
