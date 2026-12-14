import APIKit
import Foundation
import TermioCore
import VaultCrypto

/// The key to use for a vault member, resolved from this user's pin about them
/// (`docs/E2E-vaults.md` §7.5, §7.6).
enum SubjectKey: Equatable {
    /// The pinned key (own IK for this user); it matches the published key.
    case usable(Data)
    /// "<name>'s security key changed": the pin no longer matches, or a `verified` pin does not
    /// open. Stop granting to / accepting grants from them in this vault.
    case keyChanged
    /// No key bundle published ("Not set up yet").
    case unavailable
}

/// A pin opened under the label of its reported kind.
struct OpenedPin {
    var kind: Pin.Kind
    var publicKey: Data
}

extension SyncedVaultRepository {
    // MARK: Pins (§7.5)

    /// Opens `pin` only under the label of the kind the server reports. A pin that does not open
    /// (or of an unknown kind) is absent: there is never a fallback to the other label.
    func openPin(_ pin: APIPin?, subjectId: String, vaultId: String) -> OpenedPin? {
        guard let pin, let kind = Pin.Kind(rawValue: pin.kind.rawValue), let data = Data(base64URL: pin.pin),
              let vault = try? ObjectId(vaultId), let subject = try? ObjectId(subjectId),
              let key = try? Pin.open(data, kind: kind, accountKey: context.accountKey, vaultId: vault, subjectUserId: subject)
        else { return nil }
        return OpenedPin(kind: kind, publicKey: key)
    }

    /// The members screen's key state for one member record.
    func keyStatus(of member: APIMember, vaultId: String) -> VaultMemberInfo.KeyStatus {
        if member.userId == context.userId.string { return .me }
        guard let published = member.identityPublicKey.flatMap({ Data(base64URL: $0) }) else { return .notSetUp }
        guard let opened = openPin(member.pin, subjectId: member.userId, vaultId: vaultId) else { return .unverified }
        guard Pin.status(pinnedPublicKey: opened.publicKey, publishedPublicKey: published) == .matches else { return .keyChanged }
        return opened.kind == .verified ? .verified : .unverified
    }

    /// The key to grant to / accept grants from `member` in `vaultId`. Without a pin, seals the
    /// member's current key as a `tofu` pin first (✱) and then uses it (§7.6). Never writes over a
    /// `verified` pin: one that does not open counts as a changed key. Own identity is never
    /// pinned. Usable pins are cached so grants still open offline.
    func subjectKey(for member: APIMember, vaultId: String) async throws -> SubjectKey {
        if member.userId == context.userId.string { return .usable(context.identityKey.publicKeyData) }
        guard let published = member.identityPublicKey.flatMap({ Data(base64URL: $0) }) else { return .unavailable }
        if let opened = openPin(member.pin, subjectId: member.userId, vaultId: vaultId), let pin = member.pin {
            guard Pin.status(pinnedPublicKey: opened.publicKey, publishedPublicKey: published) == .matches else { return .keyChanged }
            cachePin(pin, vaultId: vaultId, subjectId: member.userId)
            return .usable(opened.publicKey)
        }
        if member.pin?.kind == .verified { return .keyChanged }
        let sealed = try Pin.seal(
            kind: .tofu, accountKey: context.accountKey, vaultId: Codec.objectId(vaultId),
            subjectUserId: Codec.objectId(member.userId), subjectPublicKey: published
        )
        let stored = try await api.putPin(
            vaultId: vaultId, subjectId: member.userId, kind: .tofu, pin: sealed.base64URLString, proof: context.accountKey.ownerProof
        )
        cachePin(stored, vaultId: vaultId, subjectId: member.userId)
        return .usable(published)
    }

    private func cachePin(_ pin: APIPin, vaultId: String, subjectId: String) {
        guard let data = Data(base64URL: pin.pin) else { return }
        try? cache.savePin(PinRecord(vaultId: vaultId, subjectId: subjectId, kind: pin.kind.rawValue, pin: data))
    }

    /// The cached pin this device opens `granterId`'s grants with.
    func cachedGranterPin(vaultId: String, granterId: String) -> (pin: Data, kind: Pin.Kind)? {
        guard let record = try? cache.pin(vaultId: vaultId, subjectId: granterId),
              let kind = Pin.Kind(rawValue: record.kind) else { return nil }
        return (record.pin, kind)
    }

    // MARK: Opening my grant (§6.2, §7.6)

    /// Before this user's current grant from another granter is opened: checks that the granter
    /// is an owner or manager in the member list and makes sure a pin about them is cached (TOFU
    /// if there is none). Returns the phase to show instead of opening, or nil.
    func grantBlock(for info: APIVault) async throws -> VaultSyncStatus.Phase? {
        guard info.me.state == .active, let grant = info.me.grant, grant.granterId != context.userId.string else { return nil }
        let members: [APIMember]
        do {
            members = try await api.members(vaultId: info.id)
        } catch let error as APIError {
            return .error(error.message)
        }
        guard let granter = members.first(where: { $0.userId == grant.granterId }), granter.role.isManagerOrAbove else {
            return .error("The vault key was granted by someone who cannot grant it.")
        }
        switch try await subjectKey(for: granter, vaultId: info.id) {
        case .usable: return nil
        case .keyChanged: return .granterKeyChanged(userId: grant.granterId)
        case .unavailable: return .error("The vault key was granted by someone without a security key.")
        }
    }
}

extension SyncedVaultRepository {
    /// The key in this user's pin (either kind) about `subjectId` in `vaultId`, or nil without a
    /// usable pin. Verification checks the other party's key against it (§7.1).
    func pinnedPublicKey(of subjectId: String, vaultId: String) async throws -> Data? {
        let members = try await api.members(vaultId: vaultId)
        guard let member = members.first(where: { $0.userId == subjectId }) else { return nil }
        return openPin(member.pin, subjectId: subjectId, vaultId: vaultId)?.publicKey
    }
}
