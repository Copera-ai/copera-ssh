import APIKit
import Foundation
import TermioCore
import VaultCrypto

/// The vault's tag list (tags outlive the hosts that use them) is one sealed item of kind
/// `tagList`: `{"kind":"tagList","tags":[…]}`. Older clients keep it as an unknown kind
/// (`docs/E2E.md` §8.2). If two devices created one concurrently, readers use the union and the
/// next write folds the extras into the item with the smallest id.
enum TagList {
    static let kind = "tagList"

    static func isTagList(_ document: ItemCodec.Document) -> Bool { document["kind"]?.stringValue == kind }

    static func tags(_ document: ItemCodec.Document) -> [String] {
        document["tags"]?.arrayValue?.compactMap(\.stringValue) ?? []
    }
}

extension SyncedVaultRepository {
    // MARK: Grants (§6.2, §6.4)

    /// §6.2: own IK for a self-grant, otherwise the pin about the granter, opened only under its own
    /// label. No pin → `untrustedGranter`.
    private func openGrant(_ grant: APIVaultGrant, pin: PinRecord?, vaultId: String) throws -> VaultKey {
        let anchor: VaultTrustAnchor
        if grant.granterId == context.userId.string {
            anchor = .selfGranted
        } else {
            guard let pin, let kind = Pin.Kind(rawValue: pin.kind) else { throw VaultCryptoError.untrustedGranter }
            anchor = try .granterPin(pin.pin, kind: kind, granterId: Codec.objectId(grant.granterId), accountKey: context.accountKey)
        }
        return try Codec.vaultGrant(grant).open(
            vaultId: Codec.objectId(vaultId), member: context.identityKey, memberId: context.userId, trustAnchor: anchor
        )
    }

    /// The pin this device goes by for the granter now; nil for a self-grant.
    private func rememberedPin(for grant: APIVaultGrant, vaultId: String) -> PinRecord? {
        guard grant.granterId != context.userId.string else { return nil }
        return try? rememberedPin(about: grant.granterId, vaultId: vaultId)
    }

    /// Re-opens every grant kept in the cache (older key versions included, so cached envelopes
    /// and unsent changes sealed under them still open after a restart). Each opens with the pin it
    /// was accepted with, whatever became of that pin since.
    func openCachedGrants(_ runtime: inout VaultRuntime) {
        let vaultId = runtime.info.id
        for record in (try? cache.read { try $0.grants(vaultId: vaultId) }) ?? [] {
            guard let grant = try? record.decodedGrant() else { continue }
            let pin: PinRecord? = if let kind = record.pinKind, let pin = record.pin {
                PinRecord(vaultId: vaultId, subjectId: grant.granterId, kind: kind, pin: pin)
            } else {
                rememberedPin(for: grant, vaultId: vaultId)
            }
            guard let key = try? openGrant(grant, pin: pin, vaultId: vaultId) else { continue }
            runtime.keys[grant.keyVersion] = key
            if record.pin == nil, let pin, let accepted = try? GrantRecord(grant, vaultId: vaultId, pin: pin) {
                try? cache.write { try $0.saveGrant(accepted) } // An older app did not store it.
            }
        }
        if runtime.info.me.state == .pending {
            runtime.phase = .waitingForAccess
        } else {
            // Without its key, the refresh opens the grant again and says what is wrong with it.
            runtime.phase = runtime.currentKey == nil ? .syncing : .offline
        }
    }

    /// Opens the member's current grant and applies the `localMaxKeyVersion` rule. Every failure
    /// becomes the phase the UI must show. `block` comes from ``grantBlock(for:)``.
    func acceptCurrentGrant(_ runtime: inout VaultRuntime, block: VaultSyncStatus.Phase? = nil) throws {
        if runtime.info.me.state == .pending {
            runtime.phase = .waitingForAccess
            return
        }
        if let block {
            runtime.phase = block
            return
        }
        guard let grant = runtime.info.me.grant else {
            runtime.phase = .waitingForKey
            return
        }
        let pin = rememberedPin(for: grant, vaultId: runtime.info.id)
        let key: VaultKey
        do {
            key = try openGrant(grant, pin: pin, vaultId: runtime.info.id)
        } catch VaultCryptoError.untrustedGranter {
            runtime.phase = .granterKeyChanged(userId: grant.granterId)
            return
        } catch {
            runtime.phase = .error("The vault key does not open.")
            return
        }
        guard let highest = try? KeyVersionPolicy.acceptGrant(
            keyVersion: grant.keyVersion, localMaxKeyVersion: runtime.localMaxKeyVersion
        ) else {
            runtime.phase = .keyRolledBack
            return
        }
        let record = try GrantRecord(grant, vaultId: runtime.info.id, pin: pin)
        try cache.write { try $0.saveGrant(record) }
        runtime.localMaxKeyVersion = highest
        runtime.keys[grant.keyVersion] = key
        switch runtime.phase {
        case .synced, .offline, .rotating: break
        default: runtime.phase = .syncing
        }
    }

    /// What the cache stores about a vault besides its items.
    func record(of runtime: VaultRuntime) throws -> VaultRecord {
        try VaultRecord(
            id: runtime.info.id, info: JSONEncoder().encode(runtime.info), cursor: runtime.cursor,
            localMaxKeyVersion: runtime.localMaxKeyVersion, removed: runtime.removed, position: runtime.position
        )
    }
}
