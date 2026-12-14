import APIKit
import Foundation
import VaultCrypto

// Access principals, teams, reconcile, members, grants, pins, leave and the directory
// (`docs/api-sharing.md`, `docs/E2E-vaults.md` §6.5, §6.6, §7.5, §9.1, §9.5).
extension FakeServer {
    // MARK: Test hooks (Copera side)

    @discardableResult
    func createTeam(name: String, participants: [String] = []) -> String {
        let id = newId()
        teams[id] = Team(id: id, name: name, participants: participants)
        teamOrder.append(id)
        return id
    }

    func addParticipant(_ userId: String, to teamId: String) {
        teams[teamId]?.participants.append(userId)
        reconcileAll()
    }

    func removeParticipant(_ userId: String, from teamId: String) {
        teams[teamId]?.participants.removeAll { $0 == userId }
        reconcileAll()
    }

    /// The member left or was removed from the Copera workspace.
    func removeFromWorkspace(_ userId: String) {
        removedFromWorkspace.insert(userId)
        reconcileAll()
    }

    func isWorkspaceMember(_ userId: String) -> Bool { users[userId] != nil && !removedFromWorkspace.contains(userId) }

    /// Replaces the user's published identity key (a new bundle, or a server lying about it).
    func replaceIdentityKey(of userId: String, with publicKey: String) {
        users[userId]?.bundle?.identityPublicKey = publicKey
    }

    /// Overwrites a stored pin (a server tampering with it); `kind` stays unless given.
    func tamperPin(vaultId: String, pinner: String, subject: String, pin: String, kind: APIPinKind? = nil) {
        let key = pinKey(vaultId, pinner, subject)
        pins[key] = StoredPin(kind: kind ?? pins[key]?.kind ?? .tofu, pin: pin)
    }

    func storedPin(vaultId: String, pinner: String, subject: String) -> StoredPin? { pins[pinKey(vaultId, pinner, subject)] }

    // MARK: Reconcile (§6.5, §9.1, §9.5)

    func reconcileAll() {
        for id in vaultOrder { reconcile(id) }
    }

    private static func rank(_ role: APIRole) -> Int {
        switch role {
        case .owner: 4
        case .manager: 3
        case .editor: 2
        case .viewer: 1
        case .unknown: 0
        }
    }

    /// The desired members (owner ∪ people ∪ team participants in the workspace) and their role.
    private func desired(_ vault: Vault) -> [String: APIRole] {
        var roles: [String: APIRole] = [:]
        for entry in vault.access {
            let people = entry.principalType == .user ? [entry.principalId] : teams[entry.principalId]?.participants ?? []
            for userId in people where isWorkspaceMember(userId) && userId != vault.ownerId {
                if Self.rank(entry.role) > Self.rank(roles[userId] ?? .unknown) { roles[userId] = entry.role }
            }
        }
        if isWorkspaceMember(vault.ownerId) { roles[vault.ownerId] = .owner }
        return roles
    }

    func reconcile(_ vaultId: String) {
        guard var vault = vaults[vaultId] else { return }
        if !isWorkspaceMember(vault.ownerId) {
            let wanted = desired(vault)
            let heir = vault.members.filter { $0.state == .active && wanted[$0.userId] != nil }
                .max { (Self.rank(wanted[$0.userId] ?? .unknown), -$0.joined) < (Self.rank(wanted[$1.userId] ?? .unknown), -$1.joined) }
            guard let heir else {
                removeMembers(of: &vault, keeping: [:])
                return dropVault(vault)
            }
            vault.ownerId = heir.userId
            vault.access.removeAll { $0.principalType == .user && $0.principalId == heir.userId }
            vault.rotationPending = true
            vaults[vaultId] = vault
            reconcile(vaultId)
            if let vault = vaults[vaultId] { emitMembership(vault, .ownerChanged, userId: heir.userId) }
            return
        }
        let wanted = desired(vault)
        removeMembers(of: &vault, keeping: wanted)
        for (userId, role) in wanted.sorted(by: { $0.key < $1.key }) {
            if let index = vault.members.firstIndex(where: { $0.userId == userId }) {
                guard vault.members[index].role != role else { continue }
                vault.members[index].role = role
                vaults[vaultId] = vault
                emitMembership(vault, .roleChanged, userId: userId)
            } else {
                vault.members.append(Member(userId: userId, role: role, joined: newJoin()))
                vaults[vaultId] = vault
                emitMembership(vault, .memberAdded, userId: userId)
                if users[userId]?.bundle != nil { emitToManagers(vault, .grantNeeded, userId: userId) }
            }
        }
        vaults[vaultId] = vault
    }

    /// Deletes every member not in `keeping`, with its grant and the pins by and about it, and
    /// cancels its verifications; `rotationPending` if it was ever granted.
    private func removeMembers(of vault: inout Vault, keeping wanted: [String: APIRole], reason: APIMembershipReason = .memberRemoved) {
        for member in vault.members where wanted[member.userId] == nil {
            vault.members.removeAll { $0.userId == member.userId }
            if member.everGranted { vault.rotationPending = true }
            pins = pins.filter { key, _ in
                let parts = key.split(separator: "/").map(String.init)
                return !(parts[0] == vault.id && (parts[1] == member.userId || parts[2] == member.userId))
            }
            for verification in verifications.values where verification.vaultId == vault.id && verification.status.isOpen
                && (verification.initiatorId == member.userId || verification.responderId == member.userId) {
                var cancelled = verification
                cancelled.status = .cancelled
                storeVerification(cancelled)
            }
            vaults[vault.id] = vault
            emitMembership(vault, reason, userId: member.userId, also: [member.userId])
        }
    }

    // MARK: Access routes

    func accessView(_ entry: AccessEntry) -> APIAccessEntry {
        let isTeam = entry.principalType == .team
        let name = isTeam ? teams[entry.principalId]?.name : users[entry.principalId]?.name
        let count = isTeam ? teams[entry.principalId]?.participants.filter(isWorkspaceMember).count : nil
        return APIAccessEntry(
            principalType: entry.principalType, principalId: entry.principalId, name: name ?? "", role: entry.role,
            memberCount: count, addedBy: entry.addedBy, addedAt: Self.date
        )
    }

    func listAccess(_ caller: Caller, vaultId: String) throws -> [APIAccessEntry] {
        try activeVault(vaultId, caller).access.map(accessView)
    }

    private func checkPrincipal(_ vault: Vault, _ type: APIPrincipalType, _ id: String, role: APIRole) throws {
        guard vault.kind == .shared else { throw Self.fail(400, .personalVault) }
        guard [.manager, .editor, .viewer].contains(role) else { throw Self.fail(400, .validationError) }
        let valid = switch type {
        case .user: isWorkspaceMember(id) && id != vault.ownerId
        case .team: teams[id] != nil
        case .unknown: false
        }
        guard valid else { throw Self.fail(400, .invalidPrincipal) }
    }

    private func changedAccess(_ vaultId: String) {
        reconcile(vaultId)
        if let vault = vaults[vaultId] { emitToManagers(vault, .accessChanged) }
    }

    func putAccess(_ caller: Caller, vaultId: String, _ body: APIPutAccessRequest, proof: Data) throws -> APIAccessEntry {
        var vault = try managedVault(vaultId, caller)
        try requireProof(caller, proof)
        try checkPrincipal(vault, body.principalType, body.principalId, role: body.role)
        let existing = vault.entry(body.principalType, body.principalId)
        if body.role == .manager || existing?.role == .manager, vault.ownerId != caller.userId { throw Self.fail(403, .ownerOnly) }
        if existing == nil, vault.access.count >= 100 { throw Self.fail(413, .limitExceeded) }
        let entry = AccessEntry(principalType: body.principalType, principalId: body.principalId, role: body.role, addedBy: caller.userId)
        vault.access.removeAll { $0.principalType == entry.principalType && $0.principalId == entry.principalId }
        vault.access.append(entry)
        vaults[vaultId] = vault
        changedAccess(vaultId)
        return accessView(entry)
    }

    func updateAccess( // swiftlint:disable:this function_parameter_count
        _ caller: Caller, vaultId: String, type: APIPrincipalType, id: String, role: APIRole, proof: Data
    ) throws -> APIAccessEntry {
        var vault = try managedVault(vaultId, caller)
        try requireProof(caller, proof)
        guard let index = vault.access.firstIndex(where: { $0.principalType == type && $0.principalId == id }) else {
            throw Self.fail(400, .notFound)
        }
        try checkPrincipal(vault, type, id, role: role)
        if role == .manager || vault.access[index].role == .manager, vault.ownerId != caller.userId { throw Self.fail(403, .ownerOnly) }
        vault.access[index].role = role
        vaults[vaultId] = vault
        changedAccess(vaultId)
        return accessView(vault.access[index])
    }

    func deleteAccess(_ caller: Caller, vaultId: String, type: APIPrincipalType, id: String) throws {
        var vault = try managedVault(vaultId, caller)
        guard let entry = vault.entry(type, id) else { throw Self.fail(400, .notFound) }
        if entry.role == .manager, vault.ownerId != caller.userId { throw Self.fail(403, .ownerOnly) }
        vault.access.removeAll { $0 == entry }
        vaults[vaultId] = vault
        changedAccess(vaultId)
    }

    // MARK: Members, grants, pins, leave

    func members(_ caller: Caller, vaultId: String) throws -> [APIMember] {
        let vault = try memberVault(vaultId, caller)
        guard vault.member(caller.userId)?.state == .active else {
            return vault.members.filter { $0.userId == caller.userId }.map { memberView($0, in: vault, viewer: caller.userId) }
        }
        let owner = vault.members.filter { $0.userId == vault.ownerId }
        let others = vault.members.filter { $0.userId != vault.ownerId }
            .sorted { (users[$0.userId]?.name ?? "") < (users[$1.userId]?.name ?? "") }
        return (owner + others).map { memberView($0, in: vault, viewer: caller.userId) }
    }

    /// Checked in the order of the "Grant" table.
    func grantMember(_ caller: Caller, vaultId: String, userId: String, grant: APIVaultGrant, proof: Data) throws -> APIMember {
        var vault = try managedVault(vaultId, caller)
        try requireProof(caller, proof)
        guard let index = vault.members.firstIndex(where: { $0.userId == userId }) else { throw Self.fail(400, .notFound) }
        guard vault.members[index].state == .pending else { throw Self.fail(409, .memberState) }
        guard users[userId]?.bundle != nil else { throw Self.fail(409, .keysNotSetUp) }
        guard !vault.rotationPending else { throw Self.fail(409, .rotationPending) }
        guard grant.userId == userId, grant.granterId == caller.userId else { throw Self.fail(400, .invalidGrant) }
        guard grant.keyVersion == vault.keyVersion else { throw Self.fail(409, .keyVersionMismatch, keyVersion: vault.keyVersion) }
        vault.members[index].state = .active
        vault.members[index].grant = grant
        vault.members[index].everGranted = true
        vaults[vaultId] = vault
        emitMembership(vault, .memberGranted, userId: userId)
        return memberView(vault.members[index], in: vault, viewer: caller.userId)
    }

    // swiftlint:disable:next function_parameter_count
    func putPin(_ caller: Caller, vaultId: String, subjectId: String, kind: APIPinKind, pin: String, proof: Data) throws -> APIPin {
        let vault = try memberVault(vaultId, caller)
        try requireProof(caller, proof)
        guard vault.member(subjectId) != nil else { throw Self.fail(400, .notFound) }
        guard subjectId != caller.userId, kind == .verified || kind == .tofu else { throw Self.fail(400, .validationError) }
        guard try Self.bytes(pin, count: 94).first == 0x01 else { throw Self.fail(400, .validationError) }
        pins[pinKey(vaultId, caller.userId, subjectId)] = StoredPin(kind: kind, pin: pin)
        hub.send(.membership(vaultId: vaultId, reason: .pinUpdated, userId: subjectId), to: [caller.userId])
        return APIPin(kind: kind, pin: pin, updatedAt: Self.date)
    }

    func leaveVault(_ caller: Caller, vaultId: String) throws {
        var vault = try memberVault(vaultId, caller)
        guard vault.ownerId != caller.userId else { throw Self.fail(409, .ownerCannotLeave) }
        let teamIds = sources(of: caller.userId, in: vault).filter { $0.principalType == .team }.map(\.principalId)
        guard teamIds.isEmpty else { throw Self.fail(409, .teamMember, teamIds: teamIds) }
        vault.access.removeAll { $0.principalType == .user && $0.principalId == caller.userId }
        var wanted = desired(vault)
        wanted[caller.userId] = nil
        removeMembers(of: &vault, keeping: wanted, reason: .memberLeft)
        vaults[vaultId] = vault
    }

    // MARK: Directory (cursor paged)

    private func page<T: Codable & Sendable & Equatable>(_ all: [T], cursor: String?, limit: Int?) -> APIPage<T> {
        let start = cursor.flatMap(Int.init) ?? 0
        let size = limit ?? directoryPageSize
        let slice = Array(all.dropFirst(start).prefix(size))
        let next = start + slice.count < all.count ? String(start + slice.count) : nil
        return APIPage(items: slice, nextCursor: next)
    }

    private static func matches(_ query: String?, _ fields: String...) -> Bool {
        guard let query = query?.lowercased(), !query.isEmpty else { return true }
        return fields.contains { $0.lowercased().contains(query) }
    }

    func directoryMembers(_ caller: Caller, query: String?, cursor: String?, limit: Int?) -> APIPage<APIDirectoryMember> {
        let all = users.values.filter { isWorkspaceMember($0.id) && Self.matches(query, $0.name, $0.email) }
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
            .map { APIDirectoryMember(userId: $0.id, name: $0.name, email: $0.email, hasKeys: $0.bundle != nil) }
        return page(all, cursor: cursor, limit: limit)
    }

    func directoryTeams(_ caller: Caller, query: String?, cursor: String?, limit: Int?) -> APIPage<APIDirectoryTeam> {
        let all = teamOrder.compactMap { teams[$0] }.filter { Self.matches(query, $0.name) }
            .map { APIDirectoryTeam(teamId: $0.id, name: $0.name, memberCount: $0.participants.filter(isWorkspaceMember).count) }
        return page(all, cursor: cursor, limit: limit)
    }
}
