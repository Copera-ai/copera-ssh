import APIKit
import Foundation
import SyncKit
import TermioCore

// MARK: Vault status, notifications

extension AccountModel {
    func status(of vault: VaultID) -> VaultSyncStatus? { statuses[vault] }

    /// The owner must rotate the key (a member left, or a removal's rotation did not land).
    func needsRotation(_ vault: VaultID) -> Bool {
        guard let info = vaultInfo[vault] else { return false }
        return info.rotationPending && info.me.role == .owner
    }

    func isOwner(of vault: VaultID) -> Bool {
        guard let info = vaultInfo[vault] else { return false }
        return info.me.role == .owner
    }

    func refreshVaults() async {
        guard let repository else { return }
        statuses = await repository.statuses()
        var infos: [VaultID: APIVault] = [:]
        for vault in await repository.vaults() {
            if let info = await repository.info(of: vault.id) { infos[vault.id] = info }
        }
        vaultInfo = infos
        orphaned = await repository.orphanedChanges()
        if let invites = try? await repository.invitations() { self.invites = invites }
        await leaveVanishedVault()
    }

    /// Access to the open vault ended (removed, left, deleted): show the personal vault instead
    /// of the stale snapshot.
    func leaveVanishedVault() async {
        guard let store, let repository else { return }
        let vaults = await repository.vaults()
        guard !vaults.contains(where: { $0.id == store.currentVaultID }),
              let personal = vaults.first(where: { $0.kind == .personal }) else { return }
        let lost = store.snapshot.vault.name
        await store.switchVault(to: personal.id)
        await store.reload()
        notice = "You no longer have access to \(lost)."
    }

    func syncNow() async {
        guard let repository else { return }
        await repository.syncNow()
        await refreshVaults()
    }

    func listenToNotifications(_ repository: SyncedVaultRepository) {
        notificationListener?.cancel()
        notificationListener = Task { [weak self] in
            let stream = await repository.notifications()
            for await event in stream {
                guard let self, !Task.isCancelled else { return }
                await self.handle(event)
            }
        }
    }

    private func handle(_ event: SyncNotification) async {
        switch event {
        case let .pairing(request):
            if request.status == .pending { beginApproval(request) }
        case .invitation, .membership:
            await store?.reload()
            await refreshVaults()
        case .statusChanged:
            guard let repository else { return }
            statuses = await repository.statuses()
            orphaned = await repository.orphanedChanges()
            await leaveVanishedVault()
        case .signedOut:
            // The server ended this session (device removed, password changed). The tokens are
            // already gone; restoring without them moves the account to `.signedOut`, keeping
            // the keys so signing in again on this Mac needs no new approval.
            try? await session?.restore()
            notice = "You were signed out. Sign in again to keep syncing."
        }
    }

    // MARK: Shared vaults

    func createSharedVault(name: String) async -> Vault? {
        guard let repository else { return nil }
        var created: Vault?
        await perform {
            created = try await repository.createSharedVault(name: name.trimmingCharacters(in: .whitespaces))
        }
        await refreshVaults()
        await store?.reload()
        return created
    }

    func renameVault(_ vault: VaultID, to name: String) async {
        guard let repository else { return }
        await perform { try await repository.renameVault(vault, to: name) }
        await store?.reload()
    }

    func loadMembers(of vault: VaultID) async {
        guard let repository else { return }
        await perform { members[vault] = try await repository.members(of: vault) }
    }

    func setRole(_ role: APIRole, for member: VaultMemberInfo, in vault: VaultID) async {
        guard let repository else { return }
        await perform { try await repository.setRole(role, for: member.userId, in: vault) }
        await loadMembers(of: vault)
    }

    /// Removes the member, then rotates the vault key (SyncKit retries on conflicts).
    func removeMember(_ member: VaultMemberInfo, from vault: VaultID) async {
        guard let repository else { return }
        await perform { try await repository.removeMember(member.userId, from: vault) }
        await loadMembers(of: vault)
        await refreshVaults()
    }

    func leave(_ vault: VaultID) async {
        guard let repository else { return }
        await perform { try await repository.leave(vault) }
        await refreshVaults()
        await store?.start()
    }

    func rotateNow(_ vault: VaultID) async {
        guard let repository else { return }
        await perform { try await repository.rotateKeys(of: vault) }
        await refreshVaults()
    }

    // MARK: Invitations

    /// Owner: sends the invitation and opens the code-comparison flow.
    func invite(email: String, role: APIRole, to vault: VaultID) async {
        guard let repository else { return }
        await perform {
            let invitation = try await repository.invite(email: email.trimmingCharacters(in: .whitespaces), role: role, to: vault)
            startOwnerFlow(invitation)
        }
        await refreshVaults()
    }

    /// Owner: resumes an outgoing invitation (from the members list).
    func startOwnerFlow(_ invitation: APIInvitation) {
        guard let repository else { return }
        let flow = repository.ownerInvitationFlow(for: invitation)
        ownerFlow = flow
        ownerInvite = (invitation, flow.state)
        mirror(flow) { [weak self] flow in
            guard let self, ownerFlow === flow else { return }
            ownerInvite = (flow.invitation, flow.state)
        }
        flow.start()
    }

    func ownerCodesMatch() async { await ownerFlow?.confirmCodesMatch() }
    func ownerCodesDontMatch() async { await ownerFlow?.codesDontMatch() }
    func cancelInvitation() async { await ownerFlow?.cancelInvitation() }

    /// Owner: cancels a pending invitation from the members list (no code round needed).
    func cancelInvitation(_ invitation: APIInvitation) async {
        guard let repository else { return }
        await perform { _ = try await repository.cancelInvitation(invitation) }
        await refreshVaults()
    }

    /// Invitee: opens an incoming invitation.
    func openInvitation(_ invitation: APIInvitation) {
        guard let repository else { return }
        let flow = repository.inviteeInvitationFlow(for: invitation)
        inviteeFlow = flow
        inviteeInvite = (invitation, flow.state)
        mirror(flow) { [weak self] flow in
            guard let self, inviteeFlow === flow else { return }
            inviteeInvite = (flow.invitation, flow.state)
        }
    }

    func acceptInvitation() async { await inviteeFlow?.accept() }
    func inviteeCodesMatch() async { await inviteeFlow?.confirmCodesMatch() }
    func inviteeCodesDontMatch() async { await inviteeFlow?.codesDontMatch() }
    func declineInvitation() async { await inviteeFlow?.decline() }

    /// Closes the invitation screen (the flow stops; a completed vault is already in the list).
    func closeInvitation() async {
        ownerFlow?.stop()
        ownerFlow = nil
        ownerInvite = nil
        inviteeFlow = nil
        inviteeInvite = nil
        await refreshVaults()
        await store?.reload()
    }

    // MARK: Refused changes

    func copyOrphanedChanges(of vault: VaultID, to destination: VaultID) async {
        guard let repository else { return }
        await perform { try await repository.copyOrphanedChanges(of: vault, to: destination) }
        orphaned = await repository.orphanedChanges()
    }

    func discardOrphanedChanges(of vault: VaultID) async {
        guard let repository else { return }
        await perform { try await repository.discardOrphanedChanges(of: vault) }
        orphaned = await repository.orphanedChanges()
    }
}
