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

    /// §6.2: own IK for a self-grant, otherwise this user's cached pin about the granter (of
    /// either kind, opened only under its own label). No pin → `untrustedGranter`.
    func trustAnchor(for grant: APIVaultGrant, info: APIVault) throws -> VaultTrustAnchor {
        if grant.granterId == context.userId.string { return .selfGranted }
        guard let cached = cachedGranterPin(vaultId: info.id, granterId: grant.granterId) else {
            throw VaultCryptoError.untrustedGranter
        }
        return try .granterPin(cached.pin, kind: cached.kind, granterId: Codec.objectId(grant.granterId), accountKey: context.accountKey)
    }

    func openGrant(_ grant: APIVaultGrant, info: APIVault) throws -> VaultKey {
        try Codec.vaultGrant(grant).open(
            vaultId: Codec.objectId(info.id), member: context.identityKey, memberId: context.userId,
            trustAnchor: trustAnchor(for: grant, info: info)
        )
    }

    /// Re-opens every grant kept in the cache (older key versions included, so cached envelopes
    /// and outbox entries sealed under them still open after a restart).
    func openCachedGrants(_ runtime: inout VaultRuntime) {
        let grants = ((try? cache.grants(vaultId: runtime.info.id)) ?? []) + [runtime.info.me.grant].compactMap(\.self)
        for grant in grants {
            if let key = try? openGrant(grant, info: runtime.info) { runtime.keys[grant.keyVersion] = key }
        }
        if runtime.info.me.state == .pending {
            runtime.phase = .waitingForAccess
        } else if runtime.currentKey == nil {
            classifyCurrentGrant(&runtime)
        }
    }

    /// Opens the member's current grant and applies the `localMaxKeyVersion` rule. Sets the
    /// phase for every failure the UI must show. `block` comes from ``grantBlock(for:)``.
    func acceptCurrentGrant(_ runtime: inout VaultRuntime, block: VaultSyncStatus.Phase? = nil) {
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
        let key: VaultKey
        do {
            key = try openGrant(grant, info: runtime.info)
        } catch VaultCryptoError.untrustedGranter {
            runtime.phase = .granterKeyChanged(userId: grant.granterId)
            return
        } catch {
            runtime.phase = .error("The vault key does not open.")
            return
        }
        do {
            runtime.localMaxKeyVersion = try KeyVersionPolicy.acceptGrant(
                keyVersion: grant.keyVersion, localMaxKeyVersion: runtime.localMaxKeyVersion
            )
        } catch {
            runtime.phase = .keyRolledBack
            return
        }
        runtime.keys[grant.keyVersion] = key
        try? cache.saveGrant(grant, vaultId: runtime.info.id)
        switch runtime.phase {
        case .waitingForAccess, .granterKeyChanged, .waitingForKey, .error: runtime.phase = .syncing
        default: break
        }
    }

    /// Offline variant: only sets the phase from the cached grant without persisting anything.
    private func classifyCurrentGrant(_ runtime: inout VaultRuntime) {
        guard let grant = runtime.info.me.grant else { return }
        do {
            _ = try openGrant(grant, info: runtime.info)
        } catch VaultCryptoError.untrustedGranter {
            runtime.phase = .granterKeyChanged(userId: grant.granterId)
        } catch {
            runtime.phase = .error("The vault key does not open.")
        }
    }

    /// Persists a vault's server info, cursor and `localMaxKeyVersion`.
    func persist(_ vault: VaultID) {
        guard let runtime = runtimes[vault], let info = try? JSONEncoder().encode(runtime.info) else { return }
        try? cache.saveVault(VaultRecord(
            id: vault.rawValue, info: info, cursor: runtime.cursor, localMaxKeyVersion: runtime.localMaxKeyVersion,
            removed: runtime.removed, position: runtime.position
        ))
    }

    /// The current vault key, for sharing flows (owner grants it to a new member).
    func currentVaultKey(_ vault: VaultID) throws -> VaultKey {
        guard let key = runtimes[vault]?.currentKey else { throw SyncError.vaultKeyUnavailable(vault) }
        return key
    }
}
