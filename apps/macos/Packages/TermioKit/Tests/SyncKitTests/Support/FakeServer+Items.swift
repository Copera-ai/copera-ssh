import APIKit
import Foundation
import VaultCrypto

// Invitations and items (`docs/api.md`).
extension FakeServer {
    // MARK: Invitations

    static func isOpen(_ status: APIInvitationStatus) -> Bool { [.pending, .accepted, .responded, .revealed].contains(status) }

    func storeInvitation(_ invitation: APIInvitation) {
        if invitations[invitation.id] == nil { invitationOrder.append(invitation.id) }
        invitations[invitation.id] = invitation
        let parties = Set([invitation.inviterId] + [invitation.inviteeId].compactMap(\.self))
        hub.send(.invite(id: invitation.id, vaultId: invitation.vaultId, status: invitation.status), to: parties)
    }

    private func invitation(_ caller: Caller, _ id: String) throws -> APIInvitation {
        guard let invitation = invitations[id], caller.userId == invitation.inviterId || caller.userId == invitation.inviteeId else {
            throw Self.fail(404, .notFound)
        }
        return invitation
    }

    private static func resetRound(_ invitation: inout APIInvitation) {
        invitation.status = .pending
        invitation.commitment = nil
        invitation.ownerNonce = nil
        invitation.inviteeNonce = nil
        invitation.inviteePublicKey = nil
        invitation.roundExpiresAt = nil
    }

    func createInvite(_ caller: Caller, vaultId: String, email: String, role: APIRole) throws -> APIInvitation {
        let vault = try ownedVault(vaultId, caller)
        guard vault.kind == .shared else { throw Self.fail(400, .personalVault) }
        guard let invitee = users.values.first(where: { $0.email == email.lowercased() }) else { throw Self.fail(404, .userNotFound) }
        let openInvite = invitations.values.contains { $0.vaultId == vaultId && $0.inviteeId == invitee.id && Self.isOpen($0.status) }
        guard invitee.id != caller.userId, vault.member(invitee.id) == nil, !openInvite else { throw Self.fail(409, .alreadyMember) }
        guard let ownerKey = users[caller.userId]?.bundle?.identityPublicKey else { throw Self.fail(409, .keysNotSetUp) }
        let invitation = APIInvitation(
            id: newId(), vaultId: vaultId, vaultName: vault.name, role: role, inviterId: caller.userId,
            inviterEmail: users[caller.userId]?.email ?? "", inviteeEmail: invitee.email, inviteeId: invitee.id,
            ownerPublicKey: ownerKey, status: .pending, createdAt: Self.date, expiresAt: Self.date
        )
        storeInvitation(invitation)
        return invitation
    }

    func listInvites(_ caller: Caller) -> APIInvites {
        let all = invitationOrder.compactMap { invitations[$0] }
        return APIInvites(incoming: all.filter { $0.inviteeId == caller.userId }, outgoing: all.filter { $0.inviterId == caller.userId })
    }

    func invite(_ caller: Caller, id: String) throws -> APIInvitation { try invitation(caller, id) }

    func acceptInvite(_ caller: Caller, id: String, commitment: String) throws -> APIInvitation {
        var invitation = try invitation(caller, id)
        guard invitation.inviteeId == caller.userId else { throw Self.fail(403, .forbidden) }
        guard invitation.status == .pending else { throw Self.fail(409, .inviteState) }
        guard let key = users[caller.userId]?.bundle?.identityPublicKey else { throw Self.fail(409, .keysNotSetUp) }
        _ = try Self.bytes(commitment, count: 32)
        invitation.inviteePublicKey = key
        invitation.commitment = commitment
        invitation.status = .accepted
        invitation.roundExpiresAt = Self.date
        storeInvitation(invitation)
        return invitation
    }

    func respondInvite(_ caller: Caller, id: String, nonce: String) throws -> APIInvitation {
        var invitation = try invitation(caller, id)
        guard invitation.inviterId == caller.userId else { throw Self.fail(403, .forbidden) }
        guard invitation.status == .accepted else { throw Self.fail(409, .inviteState) }
        _ = try Self.bytes(nonce, count: 32)
        invitation.ownerNonce = nonce
        invitation.status = .responded
        storeInvitation(invitation)
        return invitation
    }

    /// `SHA-256("termio/v1/invite-commit" ‖ inviteId ‖ vaultId ‖ inviteePub ‖ nonce)`; a mismatch
    /// resets the round to `pending`.
    func revealInvite(_ caller: Caller, id: String, nonce: String) throws -> APIInvitation {
        var invitation = try invitation(caller, id)
        guard invitation.inviteeId == caller.userId else { throw Self.fail(403, .forbidden) }
        guard invitation.status == .responded else { throw Self.fail(409, .inviteState) }
        let expected = try Self.hash(
            label: "invite-commit", Self.hexBytes(invitation.id), Self.hexBytes(invitation.vaultId),
            Self.bytes(invitation.inviteePublicKey, count: 65), Self.bytes(nonce, count: 32)
        )
        guard expected.base64URLString == invitation.commitment else {
            Self.resetRound(&invitation)
            storeInvitation(invitation)
            throw Self.fail(400, .commitmentMismatch)
        }
        invitation.inviteeNonce = nonce
        invitation.status = .revealed
        storeInvitation(invitation)
        return invitation
    }

    func restartInvite(_ caller: Caller, id: String) throws -> APIInvitation {
        var invitation = try invitation(caller, id)
        guard Self.isOpen(invitation.status) else { throw Self.fail(409, .inviteState) }
        Self.resetRound(&invitation)
        storeInvitation(invitation)
        return invitation
    }

    func closeInvite(_ caller: Caller, id: String, as status: APIInvitationStatus) throws -> APIInvitation {
        var invitation = try invitation(caller, id)
        let allowed = status == .declined ? invitation.inviteeId == caller.userId : invitation.inviterId == caller.userId
        guard allowed else { throw Self.fail(403, .forbidden) }
        guard Self.isOpen(invitation.status) else { throw Self.fail(409, .inviteState) }
        invitation.status = status
        storeInvitation(invitation)
        return invitation
    }

    // MARK: Items

    private func writableVault(_ id: String, _ caller: Caller) throws -> Vault {
        let vault = try memberVault(id, caller)
        guard vault.member(caller.userId)?.role != .viewer else { throw Self.fail(403, .readOnly) }
        return vault
    }

    static func isItemId(_ id: String) -> Bool { id.utf8.count == 22 && Data(base64URL: id)?.count == 16 }

    /// Items with `seq > cursor`, ascending; a page never splits a `seq`.
    func changes(_ caller: Caller, vaultId: String, cursor: Int, limit: Int?) throws -> APIChanges {
        let vault = try memberVault(vaultId, caller)
        let pending = vault.items.values.filter { $0.seq > cursor }.sorted { ($0.seq, $0.id) < ($1.seq, $1.id) }
        let limit = max(1, limit ?? pageLimit)
        var page: [APIItemEnvelope] = []
        for item in pending {
            if page.count >= limit, item.seq != page.last?.seq { break }
            page.append(item)
        }
        let hasMore = page.count < pending.count
        return APIChanges(items: page, cursor: page.last?.seq ?? max(cursor, vault.changeSeq), hasMore: hasMore)
    }

    func putItem(_ caller: Caller, vaultId: String, itemId: String, _ body: APIPutItemRequest) throws -> APIItemEnvelope {
        var vault = try writableVault(vaultId, caller)
        guard Self.isItemId(itemId) else { throw Self.fail(400, .validationError) }
        try Self.validateBlob(body.blob)
        guard body.keyVersion == vault.keyVersion else { throw Self.fail(409, .keyVersionMismatch, keyVersion: vault.keyVersion) }
        let current = vault.items[itemId]?.rev ?? 0
        guard body.baseRev == current else {
            versionConflicts += 1
            throw Self.fail(409, .versionConflict, rev: current)
        }
        vault.changeSeq += 1
        let envelope = APIItemEnvelope(
            id: itemId, vaultId: vaultId, rev: current + 1, seq: vault.changeSeq, keyVersion: body.keyVersion,
            blob: body.blob, deleted: false, updatedAt: Self.date
        )
        vault.items[itemId] = envelope
        vaults[vaultId] = vault
        writeLog.append(WriteRecord(vaultId: vaultId, itemId: itemId, deleted: false))
        emitVault(vault)
        return envelope
    }

    func deleteItem(_ caller: Caller, vaultId: String, itemId: String, baseRev: Int) throws -> APIItemEnvelope {
        var vault = try writableVault(vaultId, caller)
        guard let current = vault.items[itemId] else { throw Self.fail(409, .versionConflict, rev: 0) }
        guard baseRev == current.rev else {
            versionConflicts += 1
            throw Self.fail(409, .versionConflict, rev: current.rev)
        }
        if current.deleted { return current }
        vault.changeSeq += 1
        let envelope = APIItemEnvelope(
            id: itemId, vaultId: vaultId, rev: current.rev + 1, seq: vault.changeSeq, keyVersion: current.keyVersion,
            blob: nil, deleted: true, updatedAt: Self.date
        )
        vault.items[itemId] = envelope
        vaults[vaultId] = vault
        writeLog.append(WriteRecord(vaultId: vaultId, itemId: itemId, deleted: true))
        emitVault(vault)
        return envelope
    }

    func batch(_ caller: Caller, vaultId: String, _ body: APIBatchRequest) throws -> APIBatchResponse {
        var vault = try writableVault(vaultId, caller)
        guard body.keyVersion == vault.keyVersion else { throw Self.fail(409, .keyVersionMismatch, keyVersion: vault.keyVersion) }
        guard Set(body.ops.map(\.id)).count == body.ops.count, body.ops.allSatisfy({ Self.isItemId($0.id) }) else {
            throw Self.fail(400, .validationError)
        }
        let conflicts = body.ops.compactMap { op -> APIRevConflict? in
            let rev = vault.items[op.id]?.rev ?? 0
            return rev == op.baseRev ? nil : APIRevConflict(id: op.id, rev: rev)
        }
        guard conflicts.isEmpty else { throw Self.fail(409, .versionConflict, conflicts: conflicts) }
        for op in body.ops where !op.deleted { try Self.validateBlob(op.blob ?? "") }
        vault.changeSeq += 1
        var written: [APIItemEnvelope] = []
        for op in body.ops {
            let envelope = APIItemEnvelope(
                id: op.id, vaultId: vaultId, rev: op.baseRev + 1, seq: vault.changeSeq, keyVersion: body.keyVersion,
                blob: op.deleted ? nil : op.blob, deleted: op.deleted, updatedAt: Self.date
            )
            vault.items[op.id] = envelope
            written.append(envelope)
            writeLog.append(WriteRecord(vaultId: vaultId, itemId: op.id, deleted: op.deleted))
        }
        vaults[vaultId] = vault
        emitVault(vault)
        return APIBatchResponse(changeSeq: vault.changeSeq, items: written)
    }
}
