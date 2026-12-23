import APIKit
import Foundation
import VaultCrypto

// Vaults, rotation and owner transfer (`docs/api-sharing.md`).
extension FakeServer {
    // MARK: Views

    func pinKey(_ vaultId: String, _ pinner: String, _ subject: String) -> String { "\(vaultId)/\(pinner)/\(subject)" }

    func sources(of userId: String, in vault: Vault) -> [APISource] {
        vault.access.compactMap { entry in
            switch entry.principalType {
            case .user where entry.principalId == userId:
                APISource(principalType: .user, principalId: userId, name: users[userId]?.name ?? "", role: entry.role)
            case .team where teams[entry.principalId]?.participants.contains(userId) == true:
                APISource(principalType: .team, principalId: entry.principalId, name: teams[entry.principalId]?.name ?? "", role: entry.role)
            default: nil
            }
        }
    }

    func memberView(_ member: Member, in vault: Vault, viewer: String) -> APIMember {
        let own = member.userId == viewer
        var grant = own ? member.grant : nil
        if own, let withheld = withheldGrants["\(vault.id)/\(viewer)"] { grant = withheld }
        let pin = own ? nil : pins[pinKey(vault.id, viewer, member.userId)].map { APIPin(kind: $0.kind, pin: $0.pin, updatedAt: Self.date) }
        return APIMember(
            userId: member.userId, name: users[member.userId]?.name ?? "", email: users[member.userId]?.email ?? "",
            role: member.role, state: member.state, sources: sources(of: member.userId, in: vault),
            identityPublicKey: users[member.userId]?.bundle?.identityPublicKey, joinedAt: Self.date,
            grantedAt: member.state == .active ? Self.date : nil, grant: grant, pin: pin
        )
    }

    func view(_ vault: Vault, for viewer: String) -> APIVault? {
        guard let me = vault.member(viewer) else { return nil }
        return APIVault(
            id: vault.id, name: vault.name, kind: vault.kind, ownerId: vault.ownerId, keyVersion: vault.keyVersion,
            changeSeq: vault.changeSeq, rotationPending: vault.rotationPending, memberCount: vault.members.count,
            pendingCount: vault.members.filter { $0.state == .pending }.count, createdAt: Self.date, updatedAt: Self.date,
            me: memberView(me, in: vault, viewer: viewer)
        )
    }

    // MARK: Who may call

    /// A member in any state; non-members get `400 NOT_FOUND`.
    func memberVault(_ id: String, _ caller: Caller) throws -> Vault {
        guard let vault = vaults[id], vault.member(caller.userId) != nil else { throw Self.fail(400, .notFound) }
        return vault
    }

    /// An active member (`403 PENDING_MEMBER`).
    func activeVault(_ id: String, _ caller: Caller) throws -> Vault {
        let vault = try memberVault(id, caller)
        guard vault.member(caller.userId)?.state == .active else { throw Self.fail(403, .pendingMember) }
        return vault
    }

    /// An active owner or manager (`403 PENDING_MEMBER` / `403 MANAGER_ONLY`).
    func managedVault(_ id: String, _ caller: Caller) throws -> Vault {
        let vault = try activeVault(id, caller)
        guard vault.member(caller.userId)?.role.isManagerOrAbove == true else { throw Self.fail(403, .managerOnly) }
        return vault
    }

    func ownedVault(_ id: String, _ caller: Caller) throws -> Vault {
        let vault = try memberVault(id, caller)
        guard vault.ownerId == caller.userId else { throw Self.fail(403, .ownerOnly) }
        return vault
    }

    // MARK: Events

    func emitMembership(_ vault: Vault, _ reason: APIMembershipReason, userId: String? = nil, also extra: Set<String> = []) {
        hub.send(.membership(vaultId: vault.id, reason: reason, userId: userId), to: vault.memberIds.union(extra))
    }

    func emitToManagers(_ vault: Vault, _ reason: APIMembershipReason, userId: String? = nil) {
        hub.send(.membership(vaultId: vault.id, reason: reason, userId: userId), to: vault.managerIds)
    }

    func emitVault(_ vault: Vault) {
        hub.send(.vault(vaultId: vault.id, changeSeq: vault.changeSeq), to: vault.activeIds)
    }

    // MARK: Vaults

    func listVaults(_ caller: Caller) -> [APIVault] {
        vaultOrder.compactMap { vaults[$0] }.compactMap { view($0, for: caller.userId) }
    }

    func vault(_ caller: Caller, id: String) throws -> APIVault {
        let vault = try memberVault(id, caller)
        return view(vault, for: caller.userId)! // swiftlint:disable:this force_unwrapping
    }

    func createVault(_ caller: Caller, _ body: APICreateVaultRequest, proof: Data) throws -> APIVault {
        try requireProof(caller, proof)
        guard body.grant.userId == caller.userId, body.grant.granterId == caller.userId, body.grant.keyVersion == 1 else {
            throw Self.fail(400, .invalidGrant)
        }
        guard Data(hex: body.id)?.count == 12, body.id == body.id.lowercased() else { throw Self.fail(400, .validationError) }
        guard vaults[body.id] == nil else { throw Self.fail(409, .vaultExists) }
        if body.kind == .personal, vaults.values.contains(where: { $0.kind == .personal && $0.ownerId == caller.userId }) {
            throw Self.fail(409, .personalVaultExists)
        }
        var vault = Vault(id: body.id, name: body.name, kind: body.kind, ownerId: caller.userId)
        vault.members = [Member(userId: caller.userId, role: .owner, state: .active, grant: body.grant, everGranted: true, joined: newJoin())]
        vaults[vault.id] = vault
        vaultOrder.append(vault.id)
        hub.send(.membership(vaultId: vault.id, reason: .created, userId: nil), to: [caller.userId])
        return try self.vault(caller, id: vault.id)
    }

    func newJoin() -> Int {
        counter += 1
        return counter
    }

    func renameVault(_ caller: Caller, id: String, name: String) throws -> APIVault {
        _ = try managedVault(id, caller)
        guard (1...100).contains(name.count) else { throw Self.fail(400, .validationError) }
        vaults[id]?.name = name
        emitMembership(vaults[id]!, .updated) // swiftlint:disable:this force_unwrapping
        return try vault(caller, id: id)
    }

    func deleteVault(_ caller: Caller, id: String, proof: Data) throws {
        let vault = try ownedVault(id, caller)
        try requireProof(caller, proof)
        dropVault(vault)
    }

    /// Deletes a vault with its access, members, grants, pins, verifications and items.
    func dropVault(_ vault: Vault) {
        vaults[vault.id] = nil
        vaultOrder.removeAll { $0 == vault.id }
        pins = pins.filter { !$0.key.hasPrefix("\(vault.id)/") }
        verifications = verifications.filter { $0.value.vaultId != vault.id }
        emitMembership(vault, .deleted)
    }

    /// §9.5: the target must be an active member other than the caller.
    func transferOwnership(_ caller: Caller, vaultId: String, to userId: String, proof: Data) throws -> APIVault {
        var vault = try ownedVault(vaultId, caller)
        try requireProof(caller, proof)
        guard let target = vault.member(userId) else { throw Self.fail(400, .notFound) }
        guard userId != caller.userId, target.state == .active else { throw Self.fail(409, .memberState) }
        vault.access.removeAll { $0.principalType == .user && $0.principalId == userId }
        vault.access.append(AccessEntry(principalType: .user, principalId: caller.userId, role: .manager, addedBy: userId))
        vault.ownerId = userId
        vaults[vaultId] = vault
        reconcile(vaultId)
        if let vault = vaults[vaultId] { emitMembership(vault, .ownerChanged, userId: userId) }
        return try self.vault(caller, id: vaultId)
    }

    // MARK: Rotation

    /// The owner is never parked (`400 VALIDATION_ERROR`); only the owner may park a manager
    /// (`403 OWNER_ONLY`).
    private func checkParked(_ pending: Set<String>, in vault: Vault, caller: Caller) throws {
        guard !pending.contains(vault.ownerId) else { throw Self.fail(400, .validationError) }
        let managers = Set(vault.members.filter { $0.role == .manager }.map(\.userId))
        guard vault.ownerId == caller.userId || pending.isDisjoint(with: managers) else { throw Self.fail(403, .ownerOnly) }
    }

    /// One transaction, checked in the order of `docs/api-sharing.md` "Rotation".
    func rotateVault(_ caller: Caller, vaultId: String, _ body: APIRotateVaultRequest, proof: Data) throws -> APIRotateVaultResponse {
        var vault = try managedVault(vaultId, caller)
        try requireProof(caller, proof)
        if let error = refusedRotations[vaultId] { throw error }
        guard body.fromKeyVersion == vault.keyVersion else { throw Self.fail(409, .keyVersionMismatch, keyVersion: vault.keyVersion) }
        guard body.keyVersion == body.fromKeyVersion + 1 else { throw Self.fail(400, .invalidGrant) }
        let grantees = body.grants.map(\.userId)
        guard Set(grantees).count == grantees.count,
              body.grants.allSatisfy({ $0.keyVersion == body.keyVersion && $0.granterId == caller.userId })
        else { throw Self.fail(400, .invalidGrant) }
        let pending = Set(body.pendingUserIds)
        guard pending.count == body.pendingUserIds.count, pending.isDisjoint(with: grantees), !pending.contains(caller.userId) else {
            throw Self.fail(400, .validationError)
        }
        try checkParked(pending, in: vault, caller: caller)
        let covered = Set(grantees).union(pending)
        guard covered == vault.activeIds, grantees.count + pending.count == vault.activeIds.count else {
            throw Self.fail(409, .rotationMismatch)
        }
        let live = Set(vault.items.values.filter { !$0.deleted }.map(\.id))
        let items = body.items.map(\.id)
        guard Set(items) == live, items.count == live.count else { throw Self.fail(409, .rotationMismatch) }
        let conflicts = body.items.compactMap { item -> APIRevConflict? in
            let rev = vault.items[item.id]?.rev ?? 0
            return rev == item.baseRev ? nil : APIRevConflict(id: item.id, rev: rev)
        }
        guard conflicts.isEmpty else { throw Self.fail(409, .versionConflict, conflicts: conflicts) }
        for item in body.items { try Self.validateBlob(item.blob) }
        vault.changeSeq += 1
        for item in body.items {
            guard var envelope = vault.items[item.id] else { continue }
            envelope.rev += 1
            envelope.seq = vault.changeSeq
            envelope.keyVersion = body.keyVersion
            envelope.blob = item.blob
            vault.items[item.id] = envelope
        }
        for index in vault.members.indices {
            let userId = vault.members[index].userId
            if let grant = body.grants.first(where: { $0.userId == userId }) {
                vault.members[index].grant = grant
            } else if pending.contains(userId) {
                vault.members[index].grant = nil
                vault.members[index].state = .pending
            }
        }
        vault.keyVersion = body.keyVersion
        vault.rotationPending = false
        vaults[vaultId] = vault
        emitMembership(vault, .rotated)
        emitVault(vault)
        for userId in pending where users[userId]?.bundle != nil { emitToManagers(vault, .grantNeeded, userId: userId) }
        return APIRotateVaultResponse(keyVersion: vault.keyVersion, changeSeq: vault.changeSeq)
    }

    /// `93 ≤ len ≤ 65,565`, `(len − 29) mod 64 = 0`, first byte `0x01`.
    static func validateBlob(_ text: String) throws {
        guard let data = Data(base64URL: text), (93...65_565).contains(data.count), (data.count - 29) % 64 == 0, data.first == 0x01 else {
            throw fail(400, .validationError)
        }
    }
}
