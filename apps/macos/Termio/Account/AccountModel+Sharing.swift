import APIKit
import Foundation
import SyncKit
import TermioCore

// MARK: Vault status, roles, notifications

extension AccountModel {
    func status(of vault: VaultID) -> VaultSyncStatus? { statuses[vault] }

    /// My effective role in a vault (from the cached vault record).
    func role(in vault: VaultID) -> APIRole? { vaultInfo[vault]?.me.role }

    func isOwner(of vault: VaultID) -> Bool { role(in: vault) == .owner }

    /// Owner or active manager: may change access, rename and rotate.
    func canManage(_ vault: VaultID) -> Bool {
        guard let info = vaultInfo[vault] else { return false }
        return info.me.role.isManagerOrAbove && info.me.state == .active
    }

    /// The key must be rotated (someone lost access, or a removal's rotation did not land).
    func needsRotation(_ vault: VaultID) -> Bool {
        guard let info = vaultInfo[vault] else { return false }
        return info.rotationPending && canManage(vault)
    }

    /// The vault's display name (store first, then the server record).
    func vaultName(_ vault: VaultID) -> String {
        store?.vaults.first { $0.id == vault }?.name ?? vaultInfo[vault]?.name ?? "this vault"
    }

    /// A member's name from the loaded member list (nil when not loaded).
    func memberName(_ userId: String, in vault: VaultID) -> String? {
        members[vault]?.first { $0.userId == userId }?.displayName
    }

    func refreshVaults() async {
        guard let repository else { return }
        statuses = await repository.statuses()
        var infos: [VaultID: APIVault] = [:]
        for vault in await repository.vaults() {
            if let info = await repository.info(of: vault.id) { infos[vault.id] = info }
        }
        vaultInfo = infos
        await refreshHeld()
        await refreshVerifications()
        await leaveVanishedVault()
    }

    /// What waits for a person: kept and refused changes, items that do not open, the recovery key.
    func refreshHeld() async {
        guard let repository else { return }
        orphaned = await repository.orphanedChanges()
        var found: [VaultID: [UnreadableItem]] = [:]
        for (vault, status) in statuses where status.unreadableItems > 0 {
            found[vault] = try? await repository.unreadableItems(of: vault)
        }
        unreadable = found
        recoveryKeyNotice = await repository.recoveryKeyNotice()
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
        notice = .warning("You no longer have access to \(lost).")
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
        case let .verification(_, vaultId, status, _):
            await refreshVerifications()
            // A completed check turns pins `verified`: refresh the badges on screen.
            if status == .completed, let vault = VaultID(vaultId), members[vault] != nil { await reloadSharing(of: vault) }
        case let .membership(vaultId):
            await store?.reload()
            await refreshVaults()
            if let vault = VaultID(vaultId), members[vault] != nil { await reloadSharing(of: vault) }
        case let .ownerChanged(vaultId, ownerId):
            if let vault = VaultID(vaultId) { announceOwnerChange(of: vault, to: ownerId) }
            await store?.reload()
            await refreshVaults()
            if let vault = VaultID(vaultId), members[vault] != nil { await reloadSharing(of: vault) }
        case .statusChanged:
            guard let repository else { return }
            statuses = await repository.statuses()
            await refreshHeld()
            await leaveVanishedVault()
            await moveLocalItems()
        case let .moveStopped(source, destination):
            notice = .warning(HeldCopy.moveStopped(from: vaultName(source), to: vaultName(destination)))
            await refreshHeld()
        case .recoveryKey:
            await refreshHeld()
        case .signedOut:
            // The server ended this session (device removed, password changed). The tokens are
            // already gone; restoring without them moves the account to `.signedOut`, keeping
            // the keys so signing in again on this Mac needs no new approval.
            try? await session?.restore()
            notice = .warning("You were signed out. Sign in again to keep syncing.")
        }
    }

    /// "<name> is now the owner of <vault>" (name from the loaded members, else generic).
    func announceOwnerChange(of vault: VaultID, to ownerId: String) {
        let name = vaultName(vault)
        if ownerId == user?.userId {
            notice = "You are now the owner of \(name)."
        } else if let owner = memberName(ownerId, in: vault) {
            notice = "\(owner) is now the owner of \(name)."
        } else {
            notice = "\(name) has a new owner."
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

    func rotateNow(_ vault: VaultID) async {
        guard let repository else { return }
        await perform { try await repository.rotateKeys(of: vault) }
        await refreshVaults()
    }

    // MARK: Members and access

    /// Loads the members and, for active members, the access entries (Members sheet).
    func loadMembers(of vault: VaultID) async {
        guard let repository else { return }
        await perform {
            members[vault] = try await repository.members(of: vault)
            // A pending member sees only its own record; the access list needs an active member.
            if vaultInfo[vault]?.me.state != .pending {
                access[vault] = try await repository.access(of: vault)
            }
        }
    }

    /// Quiet reload after an event (no spinner, errors ignored).
    func reloadSharing(of vault: VaultID) async {
        guard let repository else { return }
        if let list = try? await repository.members(of: vault) { members[vault] = list }
        if vaultInfo[vault]?.me.state != .pending, let list = try? await repository.access(of: vault) { access[vault] = list }
    }

    /// Adds a person or team (✱); the server computes the new members, granted by SyncKit.
    @discardableResult
    func addAccess(_ type: APIPrincipalType, id: String, role: APIRole, to vault: VaultID) async -> Bool {
        guard let repository else { return false }
        await perform { try await repository.addAccess(type, id: id, role: role, to: vault) }
        let added = error == nil
        await reloadSharing(of: vault)
        await refreshVaults()
        return added
    }

    func changeAccess(_ entry: APIAccessEntry, to role: APIRole, in vault: VaultID) async {
        guard let repository, role != entry.role else { return }
        await perform { try await repository.changeAccess(entry.principalType, id: entry.principalId, role: role, in: vault) }
        await reloadSharing(of: vault)
    }

    /// Removes a person or team; members who lose every source are removed and the key rotates.
    func removeAccess(_ entry: APIAccessEntry, from vault: VaultID) async {
        guard let repository else { return }
        await perform { try await repository.removeAccess(entry.principalType, id: entry.principalId, from: vault) }
        await reloadSharing(of: vault)
        await refreshVaults()
    }

    /// "Forget security key…" (docs/E2E-vaults.md §7.5), after its confirmation.
    func forgetSecurityKey(of member: VaultMemberInfo, in vault: VaultID) async {
        guard let repository else { return }
        await perform { try await repository.forgetSecurityKey(of: member.userId, in: vault) }
        await reloadSharing(of: vault)
        await refreshVaults()
    }

    /// Owner only (✱): the member becomes the owner, I stay a manager.
    func transferOwnership(of vault: VaultID, to member: VaultMemberInfo) async {
        guard let repository else { return }
        await perform { try await repository.transferOwnership(of: vault, to: member.userId) }
        await refreshVaults()
        await reloadSharing(of: vault)
    }

    /// Leaves the vault. Returns false with `error` set when the server refuses (team member,
    /// owner).
    @discardableResult
    func leave(_ vault: VaultID) async -> Bool {
        guard let repository else { return false }
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await repository.leave(vault)
        } catch let refused as APIError where refused.code == .teamMember {
            error = teamMemberMessage(refused.teamIds ?? [], in: vault)
            return false
        } catch let refused as APIError where refused.code == .ownerCannotLeave {
            error = "You own \(vaultName(vault)). Make someone else the owner before you leave."
            return false
        } catch {
            self.error = AccountCopy.describe(error)
            return false
        }
        members[vault] = nil
        access[vault] = nil
        await refreshVaults()
        await store?.start()
        return true
    }

    /// TEAM_MEMBER: name the teams that keep me in the vault when they are known.
    private func teamMemberMessage(_ teamIds: [String], in vault: VaultID) -> String {
        let sources = members[vault]?.first { $0.keyStatus == .me }?.sources ?? []
        var names = sources.filter { $0.principalType == .team && teamIds.contains($0.principalId) }.map(\.name)
        if names.isEmpty {
            names = (access[vault] ?? []).filter { $0.principalType == .team && teamIds.contains($0.principalId) }.map(\.name)
        }
        guard !names.isEmpty else {
            return "You have access through a team. Leave the team in Copera, or ask an owner or manager to remove it."
        }
        let list = names.formatted(.list(type: .and))
        return "You have access through \(list). Leave \(names.count == 1 ? "that team" : "those teams") in Copera, "
            + "or ask an owner or manager to remove \(names.count == 1 ? "it" : "them") from this vault."
    }
}
