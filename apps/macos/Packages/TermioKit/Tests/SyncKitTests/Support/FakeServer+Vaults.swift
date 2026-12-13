import APIKit
import Foundation
import VaultCrypto

// Pairing, vaults and members (`docs/api.md`).
extension FakeServer {
    // MARK: Pairing

    private func pairingRequest(_ caller: Caller, _ id: String) throws -> APIPairingRequest {
        guard let entry = pairings[id], entry.userId == caller.userId else { throw Self.fail(404, .notFound) }
        return entry.request
    }

    private func storePairing(_ request: APIPairingRequest, userId: String) -> APIPairingRequest {
        pairings[request.id] = (request, userId)
        hub.send(.pairing(request), to: [userId])
        return request
    }

    func createPairing(_ caller: Caller, devicePublicKey: String, commitment: String) throws -> APICreatedPairing {
        guard users[caller.userId]?.bundle != nil else { throw Self.fail(409, .keysNotSetUp) }
        guard devices[caller.deviceId]?.grant == nil else { throw Self.fail(409, .pairingState) }
        _ = try Self.bytes(devicePublicKey, count: 65)
        _ = try Self.bytes(commitment, count: 32)
        for (id, entry) in pairings where entry.request.deviceId == caller.deviceId && Self.isOpen(entry.request.status) {
            pairings[id]?.request.status = .denied
        }
        let request = APIPairingRequest(
            id: newId(), deviceId: caller.deviceId, deviceName: devices[caller.deviceId]?.name ?? "", devicePublicKey: devicePublicKey,
            commitment: commitment, status: .pending, expiresAt: Self.date
        )
        _ = storePairing(request, userId: caller.userId)
        return APICreatedPairing(id: request.id, expiresAt: request.expiresAt)
    }

    static func isOpen(_ status: APIPairingStatus) -> Bool { [.pending, .responded, .revealed].contains(status) }

    func openPairings(_ caller: Caller) -> [APIPairingRequest] {
        pairings.values.filter { $0.userId == caller.userId && Self.isOpen($0.request.status) }.map(\.request).sorted { $0.id > $1.id }
    }

    func pairing(_ caller: Caller, id: String) throws -> APIPairingRequest { try pairingRequest(caller, id) }

    func respondPairing(_ caller: Caller, id: String, approverPublicKey: String) throws -> APIPairingRequest {
        var request = try pairingRequest(caller, id)
        guard devices[caller.deviceId]?.grant != nil, caller.deviceId != request.deviceId else { throw Self.fail(403, .forbidden) }
        guard request.status == .pending else { throw Self.fail(409, .pairingState) }
        _ = try Self.bytes(approverPublicKey, count: 65)
        request.approverDeviceId = caller.deviceId
        request.approverPublicKey = approverPublicKey
        request.status = .responded
        return storePairing(request, userId: caller.userId)
    }

    func revealPairing(_ caller: Caller, id: String, nonce: String) throws -> APIPairingRequest {
        var request = try pairingRequest(caller, id)
        guard caller.deviceId == request.deviceId else { throw Self.fail(403, .forbidden) }
        guard request.status == .responded else { throw Self.fail(409, .pairingState) }
        let expected = try Self.hash(
            label: "pair-commit", Self.bytes(request.devicePublicKey, count: 65), Self.bytes(nonce, count: 32)
        )
        guard expected.base64URLString == request.commitment else {
            request.status = .denied
            _ = storePairing(request, userId: caller.userId)
            throw Self.fail(400, .commitmentMismatch)
        }
        request.nonce = nonce
        request.status = .revealed
        return storePairing(request, userId: caller.userId)
    }

    func approvePairing(_ caller: Caller, id: String, wrap: String, proof: Data) throws -> APIPairingRequest {
        var request = try pairingRequest(caller, id)
        guard request.approverDeviceId == caller.deviceId else { throw Self.fail(403, .forbidden) }
        try requireProof(caller, proof)
        guard request.status == .revealed, let approverKey = request.approverPublicKey else { throw Self.fail(409, .pairingState) }
        let grant = APIDeviceGrant(approverPublicKey: approverKey, wrap: wrap)
        devices[request.deviceId]?.grant = grant
        devices[request.deviceId]?.publicKey = request.devicePublicKey
        request.grant = grant
        request.status = .approved
        return storePairing(request, userId: caller.userId)
    }

    func denyPairing(_ caller: Caller, id: String) throws -> APIPairingRequest {
        var request = try pairingRequest(caller, id)
        guard Self.isOpen(request.status) else { throw Self.fail(409, .pairingState) }
        request.status = .denied
        return storePairing(request, userId: caller.userId)
    }

    // MARK: Vault views

    func memberView(_ member: Member, in vault: Vault, viewer: String) -> APIMember {
        let own = member.userId == viewer
        var grant = own ? member.grant : nil
        if own, let withheld = withheldGrants["\(vault.id)/\(viewer)"] { grant = withheld }
        return APIMember(
            userId: member.userId, email: users[member.userId]?.email ?? "", name: users[member.userId]?.name ?? "",
            role: member.role, identityPublicKey: users[member.userId]?.bundle?.identityPublicKey, joinedAt: Self.date,
            grant: grant, ownerPin: own ? member.ownerPin : nil, memberPin: viewer == vault.ownerId ? member.memberPin : nil
        )
    }

    func view(_ vault: Vault, for viewer: String) -> APIVault? {
        guard let me = vault.member(viewer) else { return nil }
        return APIVault(
            id: vault.id, name: vault.name, kind: vault.kind, ownerId: vault.ownerId, keyVersion: vault.keyVersion,
            changeSeq: vault.changeSeq, rotationPending: vault.rotationPending, memberCount: vault.members.count,
            createdAt: Self.date, updatedAt: Self.date, me: memberView(me, in: vault, viewer: viewer)
        )
    }

    /// Non-members get `404 NOT_FOUND`.
    func memberVault(_ id: String, _ caller: Caller) throws -> Vault {
        guard let vault = vaults[id], vault.member(caller.userId) != nil else { throw Self.fail(404, .notFound) }
        return vault
    }

    func ownedVault(_ id: String, _ caller: Caller) throws -> Vault {
        let vault = try memberVault(id, caller)
        guard vault.ownerId == caller.userId else { throw Self.fail(403, .ownerOnly) }
        return vault
    }

    func emitMembership(_ vault: Vault, _ reason: APIMembershipReason, userId: String? = nil, also extra: Set<String> = []) {
        hub.send(.membership(vaultId: vault.id, reason: reason, userId: userId), to: vault.memberIds.union(extra))
    }

    func emitVault(_ vault: Vault) {
        hub.send(.vault(vaultId: vault.id, changeSeq: vault.changeSeq), to: vault.memberIds)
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
        vault.members = [Member(userId: caller.userId, role: .owner, grant: body.grant)]
        vaults[vault.id] = vault
        vaultOrder.append(vault.id)
        emitMembership(vault, .created)
        return try self.vault(caller, id: vault.id)
    }

    func renameVault(_ caller: Caller, id: String, name: String) throws -> APIVault {
        _ = try ownedVault(id, caller)
        vaults[id]?.name = name
        emitMembership(vaults[id]!, .updated) // swiftlint:disable:this force_unwrapping
        return try vault(caller, id: id)
    }

    func deleteVault(_ caller: Caller, id: String, proof: Data) throws {
        let vault = try ownedVault(id, caller)
        try requireProof(caller, proof)
        vaults[id] = nil
        vaultOrder.removeAll { $0 == id }
        invitations = invitations.filter { $0.value.vaultId != id }
        emitMembership(vault, .deleted)
    }

    // MARK: Members

    func members(_ caller: Caller, vaultId: String) throws -> [APIMember] {
        let vault = try memberVault(vaultId, caller)
        return vault.members.map { memberView($0, in: vault, viewer: caller.userId) }
    }

    func setRole(_ caller: Caller, vaultId: String, userId: String, role: APIRole) throws -> APIMember {
        var vault = try ownedVault(vaultId, caller)
        guard let index = vault.members.firstIndex(where: { $0.userId == userId }) else { throw Self.fail(404, .notFound) }
        guard userId != vault.ownerId, role == .editor || role == .viewer else { throw Self.fail(400, .validationError) }
        vault.members[index].role = role
        vaults[vaultId] = vault
        emitMembership(vault, .roleChanged, userId: userId)
        return memberView(vault.members[index], in: vault, viewer: caller.userId)
    }

    private func dropMember(_ userId: String, from vaultId: String, reason: APIMembershipReason) {
        guard var vault = vaults[vaultId] else { return }
        vault.members.removeAll { $0.userId == userId }
        vault.rotationPending = true
        vaults[vaultId] = vault
        emitMembership(vault, reason, userId: userId, also: [userId])
    }

    func removeMember(_ caller: Caller, vaultId: String, userId: String) throws {
        let vault = try ownedVault(vaultId, caller)
        guard userId != vault.ownerId else { throw Self.fail(403, .forbidden) }
        guard vault.member(userId) != nil else { throw Self.fail(404, .notFound) }
        dropMember(userId, from: vaultId, reason: .memberRemoved)
    }

    func leaveVault(_ caller: Caller, vaultId: String) throws {
        let vault = try memberVault(vaultId, caller)
        guard vault.ownerId != caller.userId else { throw Self.fail(403, .forbidden) }
        dropMember(caller.userId, from: vaultId, reason: .memberLeft)
    }

    func grantMember(_ caller: Caller, vaultId: String, userId: String, _ body: APIGrantMemberRequest, proof: Data) throws -> APIMember {
        var vault = try ownedVault(vaultId, caller)
        try requireProof(caller, proof)
        guard var invitation = invitations[body.inviteId], invitation.vaultId == vaultId, invitation.inviteeId == userId,
              invitation.status == .revealed
        else { throw Self.fail(409, .inviteState) }
        guard body.grant.userId == userId, body.grant.granterId == vault.ownerId, body.grant.keyVersion == vault.keyVersion else {
            throw Self.fail(400, .invalidGrant)
        }
        _ = try Self.bytes(body.memberPin, count: 94)
        let member = Member(userId: userId, role: invitation.role, grant: body.grant, memberPin: body.memberPin)
        vault.members.append(member)
        vaults[vaultId] = vault
        invitation.status = .completed
        storeInvitation(invitation)
        emitMembership(vault, .memberAdded, userId: userId)
        return memberView(member, in: vault, viewer: caller.userId)
    }

    func putOwnerPin(_ caller: Caller, vaultId: String, ownerPin: String, proof: Data) throws -> APIMember {
        var vault = try memberVault(vaultId, caller)
        guard vault.ownerId != caller.userId else { throw Self.fail(403, .forbidden) }
        try requireProof(caller, proof)
        _ = try Self.bytes(ownerPin, count: 94)
        guard let index = vault.members.firstIndex(where: { $0.userId == caller.userId }) else { throw Self.fail(404, .notFound) }
        vault.members[index].ownerPin = ownerPin
        vaults[vaultId] = vault
        emitMembership(vault, .pinUpdated, userId: caller.userId)
        return memberView(vault.members[index], in: vault, viewer: caller.userId)
    }

    /// One transaction, checked in the order of `docs/api.md` "Rotate".
    func rotateVault(_ caller: Caller, vaultId: String, _ body: APIRotateVaultRequest, proof: Data) throws -> APIRotateVaultResponse {
        var vault = try ownedVault(vaultId, caller)
        try requireProof(caller, proof)
        guard body.fromKeyVersion == vault.keyVersion else { throw Self.fail(409, .keyVersionMismatch, keyVersion: vault.keyVersion) }
        guard body.keyVersion == body.fromKeyVersion + 1 else { throw Self.fail(400, .invalidGrant) }
        let removing = Set(body.removeUserIds)
        guard removing.isSubset(of: vault.memberIds), !removing.contains(vault.ownerId) else { throw Self.fail(409, .rotationMismatch) }
        let remaining = vault.memberIds.subtracting(removing)
        let grantees = body.grants.map(\.userId)
        guard Set(grantees) == remaining, grantees.count == remaining.count else { throw Self.fail(409, .rotationMismatch) }
        guard body.grants.allSatisfy({ $0.keyVersion == body.keyVersion && $0.granterId == vault.ownerId }) else {
            throw Self.fail(400, .invalidGrant)
        }
        let live = Set(vault.items.values.filter { !$0.deleted }.map(\.id))
        let covered = body.items.map(\.id)
        guard Set(covered) == live, covered.count == live.count else { throw Self.fail(409, .rotationMismatch) }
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
        vault.members.removeAll { removing.contains($0.userId) }
        for grant in body.grants {
            if let index = vault.members.firstIndex(where: { $0.userId == grant.userId }) { vault.members[index].grant = grant }
        }
        vault.keyVersion = body.keyVersion
        vault.rotationPending = false
        vaults[vaultId] = vault
        emitVault(vault)
        emitMembership(vault, .rotated, also: removing)
        return APIRotateVaultResponse(keyVersion: vault.keyVersion, changeSeq: vault.changeSeq)
    }

    /// `93 ≤ len ≤ 65,565`, `(len − 29) mod 64 = 0`, first byte `0x01`.
    static func validateBlob(_ text: String) throws {
        guard let data = Data(base64URL: text), (93...65_565).contains(data.count), (data.count - 29) % 64 == 0, data.first == 0x01 else {
            throw fail(400, .validationError)
        }
    }
}
