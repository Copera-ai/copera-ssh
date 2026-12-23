import APIKit
import Foundation
import TermioCore
import VaultCrypto

/// The key to use for a vault member, resolved from this user's pin about them
/// (`docs/E2E-vaults.md` §7.5, §7.6).
enum SubjectKey: Equatable {
    /// The pinned key (own IK for this user); it matches the published key.
    case usable(Data)
    /// "<name>'s security key changed": not the pinned one, or a pin that must open does not. Stop
    /// granting to / accepting grants from them in this vault.
    case keyChanged
    /// No usable key published ("Not set up yet").
    case unavailable
}

/// The pin that counts for a member.
struct ChosenPin {
    /// How the key was accepted.
    var kind: Pin.Kind
    /// nil for a pin that must open and does not: that counts as a changed key.
    var publicKey: Data?

    func isKeyChanged(_ published: Data) -> Bool {
        guard let publicKey else { return true }
        return Pin.status(pinnedPublicKey: publicKey, publishedPublicKey: published) != .matches
    }
}

extension SyncedVaultRepository {
    // MARK: Pins (§7.5)

    /// The pin that counts, in the order of §7.5: a `verified` one of the server, the remembered
    /// one, a `tofu` one of the server. The server can hide a pin, so it is not asked to remember
    /// for this device. A pin that opens is remembered. nil when there is none: trust on first use.
    func choosePin(_ returned: APIPin?, subjectId: String, vaultId: String) throws -> ChosenPin? {
        let fromServer: PinRecord? = returned.flatMap { pin in
            guard Pin.Kind(rawValue: pin.kind.rawValue) != nil, let data = Data(base64URL: pin.pin) else { return nil }
            return PinRecord(vaultId: vaultId, subjectId: subjectId, kind: pin.kind.rawValue, pin: data)
        }
        func remember(_ kind: Pin.Kind) throws -> ChosenPin {
            let publicKey = fromServer.flatMap(openPin)
            if let fromServer, publicKey != nil { try cache.write { try fromServer.save($0) } }
            return ChosenPin(kind: kind, publicKey: publicKey)
        }
        if returned?.kind == .verified { return try remember(.verified) }
        if let remembered = try rememberedPin(about: subjectId, vaultId: vaultId) {
            return ChosenPin(kind: Pin.Kind(rawValue: remembered.kind) ?? .tofu, publicKey: openPin(remembered))
        }
        let first = try remember(.tofu)
        return first.publicKey == nil ? nil : first
    }

    /// Opened only under the label of its kind: the other one is never tried.
    private func openPin(_ record: PinRecord) -> Data? {
        guard let kind = Pin.Kind(rawValue: record.kind), let vault = try? ObjectId(record.vaultId),
              let subject = try? ObjectId(record.subjectId) else { return nil }
        return try? Pin.open(record.pin, kind: kind, accountKey: context.accountKey, vaultId: vault, subjectUserId: subject)
    }

    func rememberedPin(about subjectId: String, vaultId: String) throws -> PinRecord? {
        try cache.read { try $0.pin(vaultId: vaultId, subjectId: subjectId) }
    }

    /// The members screen's record of one member.
    func describe(_ member: APIMember, vaultId: String) throws -> VaultMemberInfo {
        var info = VaultMemberInfo(
            userId: member.userId, email: member.email, name: member.name, role: member.role, state: member.state,
            sources: member.sources, keyStatus: .me
        )
        if member.userId == context.userId.string { return info }
        guard let published = member.identityPublicKey.flatMap({ Data(base64URL: $0) }) else {
            info.keyStatus = .notSetUp
            return info
        }
        let pin = try choosePin(member.pin, subjectId: member.userId, vaultId: vaultId)
        if let pin, pin.isKeyChanged(published) {
            info.keyStatus = .keyChanged
            info.canForgetKey = try rememberedPin(about: member.userId, vaultId: vaultId) != nil
        } else {
            info.keyStatus = pin?.kind == .verified ? .verified : .unverified
        }
        return info
    }

    /// The key to grant to / accept grants from `member` in `vaultId`. Only without any pin, on the
    /// server or remembered, the published key is pinned as `tofu` first (✱, §7.6). Own identity is
    /// never pinned.
    func subjectKey(for member: APIMember, vaultId: String) async throws -> SubjectKey {
        if member.userId == context.userId.string { return .usable(context.identityKey.publicKeyData) }
        guard let published = member.identityPublicKey.flatMap({ Data(base64URL: $0) }) else { return .unavailable }
        if let pin = try choosePin(member.pin, subjectId: member.userId, vaultId: vaultId) {
            return pin.isKeyChanged(published) ? .keyChanged : .usable(published)
        }
        let sealed: Data
        do {
            sealed = try Pin.seal(
                kind: .tofu, accountKey: context.accountKey, vaultId: Codec.objectId(vaultId),
                subjectUserId: Codec.objectId(member.userId), subjectPublicKey: published
            )
        } catch is VaultCryptoError {
            return .unavailable // Not a P-256 key.
        }
        _ = try await api.putPin(
            vaultId: vaultId, subjectId: member.userId, kind: .tofu, pin: sealed.base64URLString, proof: context.accountKey.ownerProof
        )
        // What was sent, not the server's echo. A pin stored while it was sent stays.
        let first = PinRecord(vaultId: vaultId, subjectId: member.userId, kind: Pin.Kind.tofu.rawValue, pin: sealed)
        let remembered = try cache.write { db in
            if let stored = try db.pin(vaultId: vaultId, subjectId: member.userId) { return stored }
            try first.save(db)
            return first
        }
        return openPin(remembered) == published ? .usable(published) : .keyChanged
    }

    /// The pin that `confirm` has just stored for a member: from now on this device goes by it,
    /// whatever the server returns.
    func rememberVerifiedPin(_ pin: Data, about subjectId: String, vaultId: String) throws {
        let record = PinRecord(vaultId: vaultId, subjectId: subjectId, kind: Pin.Kind.verified.rawValue, pin: pin)
        try cache.write { try record.save($0) }
    }

    /// Their status in the members list, by the pin that counts (§7.5).
    func isVerified(_ userId: String, vaultId: String) async throws -> Bool {
        do {
            guard let member = try await api.members(vaultId: vaultId).first(where: { $0.userId == userId }) else { return false }
            return try describe(member, vaultId: vaultId).keyStatus == .verified
        } catch let error as APIError where [.notFound, .forbidden, .pendingMember].contains(error.code) {
            return false
        }
    }

    /// §7.1: the other party's key in a verification must be the pinned one, if there is a pin.
    func checkPinnedKey(_ publicKey: Data, of subjectId: String, vaultId: String) async throws {
        let member = try await api.members(vaultId: vaultId).first { $0.userId == subjectId }
        if try choosePin(member?.pin, subjectId: subjectId, vaultId: vaultId)?.isKeyChanged(publicKey) == true {
            throw SyncError.securityKeyChanged(userId: subjectId)
        }
    }

    /// "Forget security key…", a person's way out of a changed key, on this Mac only. Confirm it
    /// with: "<name>'s security key is not the one you accepted before. This should not happen,
    /// even when someone is removed and added again. Talk to <name> before you continue." They show
    /// as unverified afterwards. If they still show a changed key, the server holds a pin that does
    /// not match: they must be removed and added again.
    public func forgetSecurityKey(of userId: String, in vault: VaultID) async throws {
        await acquireNetwork()
        defer { releaseNetwork() }
        try cache.write { try $0.deletePin(vaultId: vault.rawValue, subjectId: userId) }
        post(.membership(vaultId: vault.rawValue))
        requestSync(refresh: true)
    }

    // MARK: Opening my grant (§6.2, §7.6)

    /// Before this user's current grant from another granter is opened: checks that the granter
    /// is an owner or manager in the member list and makes sure a pin about them is remembered
    /// (TOFU if there is none). Returns the phase to show instead of opening, or nil.
    func grantBlock(for info: APIVault) async throws -> VaultSyncStatus.Phase? {
        guard info.me.state == .active, let grant = info.me.grant, grant.granterId != context.userId.string else { return nil }
        do {
            let members = try await api.members(vaultId: info.id)
            guard let granter = members.first(where: { $0.userId == grant.granterId }), granter.role.isManagerOrAbove else {
                return .error("The vault key was granted by someone who cannot grant it.")
            }
            switch try await subjectKey(for: granter, vaultId: info.id) {
            case .usable: return nil
            case .keyChanged: return .granterKeyChanged(userId: grant.granterId)
            case .unavailable: return .error("The vault key was granted by someone without a security key.")
            }
        } catch let error as APIError where error.retryAfter == nil {
            return .error(error.message)
        }
    }
}
