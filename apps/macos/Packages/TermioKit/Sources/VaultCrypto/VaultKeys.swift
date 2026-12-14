import CryptoKit
import Foundation

/// A vault key VK at one `keyVersion` (§3, §6) with its derived `itemKey`.
/// CryptoKit zeroes `SymmetricKey` storage when it is released.
public struct VaultKey: Sendable, CustomStringConvertible {
    let key: SymmetricKey
    public let keyVersion: Int
    /// `HKDF(VK, "item")`.
    let itemKey: SymmetricKey

    public init(bytes: Data, keyVersion: Int) throws {
        guard VaultCrypto.keyVersionRange.contains(keyVersion) else { throw VaultCryptoError.invalidInput("keyVersion out of range") }
        key = try Primitives.symmetricKey(bytes, "vault key")
        self.keyVersion = keyVersion
        itemKey = Primitives.hkdf(key, .item)
    }

    /// A new VK (vault creation: `keyVersion` 1; rotation: current + 1).
    public static func generate(keyVersion: Int, using random: some RandomSource = SystemRandom()) throws -> VaultKey {
        try VaultKey(bytes: random.bytes(VaultCrypto.keySize), keyVersion: keyVersion)
    }

    var rawBytes: Data { key.rawBytes }

    public var description: String { "VaultKey(v\(keyVersion), redacted)" }
}

/// `{userId, keyVersion, granterId, ephemeralPublicKey, wrap}` (§6.2, §12.3).
public struct VaultGrant: Sendable, Equatable {
    public var userId: ObjectId
    public var keyVersion: Int
    public var granterId: ObjectId
    public var ephemeralPublicKey: Data
    public var wrap: Data

    public init(userId: ObjectId, keyVersion: Int, granterId: ObjectId, ephemeralPublicKey: Data, wrap: Data) {
        self.userId = userId
        self.keyVersion = keyVersion
        self.granterId = granterId
        self.ephemeralPublicKey = ephemeralPublicKey
        self.wrap = wrap
    }

    /// `vaultId ‖ userId ‖ u32be(keyVersion)`.
    static func context(vaultId: ObjectId, userId: ObjectId, keyVersion: Int) throws -> Data {
        try vaultId.bytes + userId.bytes + Primitives.keyVersionBytes(keyVersion)
    }

    /// `HKDF(ECDH(E, IK_m) ‖ ECDH(IK_g, IK_m), "vault-grant", salt = E_pub ‖ IK_g_pub ‖ IK_m_pub)`.
    static func grantKey(ikm: Data, ephemeralPublicKey: Data, granterPublicKey: Data, memberPublicKey: Data) -> SymmetricKey {
        Primitives.hkdf(ikm, .vaultGrant, salt: ephemeralPublicKey + granterPublicKey + memberPublicKey)
    }

    /// Granter side. `memberPublicKey` MUST come from the owner's own IK (self-grant) or its
    /// `memberPin` (§7.5), never from the server's current `identityPublicKey`.
    public static func create( // swiftlint:disable:this function_parameter_count
        vaultKey: VaultKey, vaultId: ObjectId, granter: IdentityKey, granterId: ObjectId, memberId: ObjectId, memberPublicKey: Data
    ) throws -> VaultGrant {
        try create(
            vaultKey: vaultKey, vaultId: vaultId, granter: granter, granterId: granterId,
            memberId: memberId, memberPublicKey: memberPublicKey, ephemeral: .generate(), nonce: AES.GCM.Nonce()
        )
    }

    // swiftlint:disable:next function_parameter_count
    static func create(
        vaultKey: VaultKey, vaultId: ObjectId, granter: IdentityKey, granterId: ObjectId,
        memberId: ObjectId, memberPublicKey: Data, ephemeral: EphemeralKey, nonce: AES.GCM.Nonce
    ) throws -> VaultGrant {
        let member = try P256Codec.publicKey(memberPublicKey)
        let memberData = member.x963Representation
        let ikm = try P256Codec.ecdh(ephemeral.privateKey, member) + P256Codec.ecdh(granter.privateKey, member)
        let grantKey = grantKey(
            ikm: ikm, ephemeralPublicKey: ephemeral.publicKeyData, granterPublicKey: granter.publicKeyData, memberPublicKey: memberData
        )
        let context = try context(vaultId: vaultId, userId: memberId, keyVersion: vaultKey.keyVersion)
        let wrap = try Seal.seal(vaultKey.rawBytes, key: grantKey, label: .vaultGrant, context: context, nonce: nonce)
        return VaultGrant(userId: memberId, keyVersion: vaultKey.keyVersion, granterId: granterId, ephemeralPublicKey: ephemeral.publicKeyData, wrap: wrap)
    }

    /// Member side, primitive: opens with `granterPublicKey` as given. Prefer
    /// ``open(vaultId:member:memberId:trustAnchor:)``, which resolves the trust anchor.
    static func openRaw(
        _ grant: VaultGrant, vaultId: ObjectId, member: IdentityKey, granterPublicKey: Data
    ) throws -> VaultKey {
        // Every input is validated before any cryptography (§2).
        let context = try context(vaultId: vaultId, userId: grant.userId, keyVersion: grant.keyVersion)
        let granter = try P256Codec.publicKey(granterPublicKey)
        let ephemeral = try P256Codec.publicKey(grant.ephemeralPublicKey)
        let ikm = try P256Codec.ecdh(member.privateKey, ephemeral) + P256Codec.ecdh(member.privateKey, granter)
        let grantKey = grantKey(
            ikm: ikm, ephemeralPublicKey: ephemeral.x963Representation,
            granterPublicKey: granter.x963Representation, memberPublicKey: member.publicKeyData
        )
        let bytes = try Seal.open(grant.wrap, key: grantKey, label: .vaultGrant, context: context)
        return try VaultKey(bytes: bytes, keyVersion: grant.keyVersion)
    }

    /// Opens this member's grant (§6.2) with the granter key taken from the trust anchor,
    /// never from the server. `untrustedGranter` when the anchor is missing, does not open, or
    /// the grant does not open with the pinned key; `authentication` for a self-grant that
    /// does not open.
    public func open(vaultId: ObjectId, member: IdentityKey, memberId: ObjectId, trustAnchor: VaultTrustAnchor) throws -> VaultKey {
        guard userId == memberId else { throw VaultCryptoError.invalidInput("grant is for another user") }
        switch trustAnchor {
        case .selfGranted:
            guard granterId == memberId else { throw VaultCryptoError.untrustedGranter }
            return try Self.openRaw(self, vaultId: vaultId, member: member, granterPublicKey: member.publicKeyData)
        case let .ownerPin(pin, ownerId, accountKey):
            return try openPinned(vaultId: vaultId, member: member, pin: pin, kind: .verified, pinnedGranterId: ownerId, accountKey: accountKey)
        case let .granterPin(pin, kind, pinnedGranterId, accountKey):
            return try openPinned(vaultId: vaultId, member: member, pin: pin, kind: kind, pinnedGranterId: pinnedGranterId, accountKey: accountKey)
        }
    }

    // swiftlint:disable:next function_parameter_count
    private func openPinned(
        vaultId: ObjectId, member: IdentityKey, pin: Data?, kind: Pin.Kind, pinnedGranterId: ObjectId, accountKey: AccountKey
    ) throws -> VaultKey {
        guard granterId == pinnedGranterId, let pin else { throw VaultCryptoError.untrustedGranter }
        guard let granterKey = try? Pin.open(pin, kind: kind, accountKey: accountKey, vaultId: vaultId, subjectUserId: pinnedGranterId) else {
            throw VaultCryptoError.untrustedGranter
        }
        do {
            return try Self.openRaw(self, vaultId: vaultId, member: member, granterPublicKey: granterKey)
        } catch VaultCryptoError.authentication {
            throw VaultCryptoError.untrustedGranter
        }
    }
}

/// Where a member takes the granter's public key from (§6.2).
public enum VaultTrustAnchor: Sendable {
    /// Own vault (`g == m`): the member's own IK.
    case selfGranted
    /// Shared vault: the member's `ownerPin` (nil if the server has none), opened with this
    /// account's wrapKey. `ownerId` is the vault owner's user id.
    case ownerPin(Data?, ownerId: ObjectId, accountKey: AccountKey)
    /// Shared vault, rev 2: this member's own pin (of either kind) for the grant's granter, an
    /// owner or manager of the vault. The caller checks the granter's role in the member list;
    /// this layer checks that `grant.granterId == granterId` and that the grant opens with the
    /// pinned key.
    case granterPin(Data?, kind: Pin.Kind, granterId: ObjectId, accountKey: AccountKey)
}

/// `localMaxKeyVersion` and the stale-item rule (§6.4, §8.4).
public enum KeyVersionPolicy {
    /// Call after a grant opened. Returns the new `localMaxKeyVersion` to persist, or throws
    /// `staleKeyVersion` when the server served an older grant ("key was rolled back": do not
    /// use it and do not write to the vault).
    public static func acceptGrant(keyVersion: Int, localMaxKeyVersion: Int?) throws -> Int {
        let previous = localMaxKeyVersion ?? 0
        guard keyVersion >= previous else { throw VaultCryptoError.staleKeyVersion }
        return keyVersion
    }

    /// A live item sealed under a `keyVersion` lower than the vault's current one is invalid.
    public static func checkItem(itemKeyVersion: Int, vaultKeyVersion: Int) throws {
        guard itemKeyVersion >= vaultKeyVersion else { throw VaultCryptoError.staleKeyVersion }
    }

    /// What a reader may do with a live item (§8.4).
    public enum ItemReadiness: Sendable, Equatable {
        /// Sealed under the grant this client holds: open it.
        case openable
        /// Sealed under a newer `keyVersion` than the grant this client holds (a rotation it has
        /// not caught up with). Not an error: re-fetch the member record and open the new grant
        /// (§6.4) before applying the change; do not advance the sync cursor past this item. If
        /// the server still offers only the older grant, show "Waiting for new key", read-only.
        case awaitingNewerGrant(itemKeyVersion: Int)
    }

    /// Classifies a live item against the vault's current `keyVersion` and the newest grant this
    /// client opened (`localMaxKeyVersion`). Throws `staleKeyVersion` when the item is older
    /// than either (removed member or rolled-back server).
    public static func classifyItem(itemKeyVersion: Int, vaultKeyVersion: Int, localMaxKeyVersion: Int) throws -> ItemReadiness {
        guard itemKeyVersion >= max(vaultKeyVersion, localMaxKeyVersion) else { throw VaultCryptoError.staleKeyVersion }
        return itemKeyVersion > localMaxKeyVersion ? .awaitingNewerGrant(itemKeyVersion: itemKeyVersion) : .openable
    }

    /// Writers seal only under `localMaxKeyVersion`.
    public static func checkWrite(vaultKey: VaultKey, localMaxKeyVersion: Int) throws {
        guard vaultKey.keyVersion == localMaxKeyVersion else { throw VaultCryptoError.staleKeyVersion }
    }
}

/// Pins (§7.5): `seal(wrapKey of the pinning user, L, vaultId ‖ subjectUserId, IK_pub)` with
/// `L = "pin"` for a verified pin and `L = "pin-tofu"` for a trust-on-first-use pin.
public enum Pin {
    public static let sealedSize = 94

    /// Trust level of a pin. The label, not a server field, carries it: a pin opens only with
    /// the label it was sealed under. Raw values are the API's `kind` strings.
    public enum Kind: String, Sendable, CaseIterable {
        /// Written after a security-code comparison (§7). Label `pin`.
        case verified
        /// Written automatically the first time a subject's key is needed (§7.6). Label `pin-tofu`.
        case tofu

        public var label: Seal.Label {
            switch self {
            case .verified: .pin
            case .tofu: .pinTofu
            }
        }

        /// Parses the API's `kind` string; anything else is `invalidInput`.
        public static func parse(_ value: String) throws -> Kind {
            guard let kind = Kind(rawValue: value) else { throw VaultCryptoError.invalidInput("unknown pin kind") }
            return kind
        }
    }

    public static func seal(
        kind: Kind = .verified, accountKey: AccountKey, vaultId: ObjectId, subjectUserId: ObjectId, subjectPublicKey: Data
    ) throws -> Data {
        try Seal.seal(
            P256Codec.validatedPublicKey(subjectPublicKey), key: accountKey.wrapKey, label: kind.label,
            context: vaultId.bytes + subjectUserId.bytes
        )
    }

    static func seal(
        kind: Kind = .verified, accountKey: AccountKey, vaultId: ObjectId, subjectUserId: ObjectId, subjectPublicKey: Data,
        nonce: AES.GCM.Nonce
    ) throws -> Data {
        try Seal.seal(
            P256Codec.validatedPublicKey(subjectPublicKey), key: accountKey.wrapKey, label: kind.label,
            context: vaultId.bytes + subjectUserId.bytes, nonce: nonce
        )
    }

    /// The pinned 65-byte identity public key. A pin opened with the other kind's label fails
    /// with `authentication`.
    public static func open(
        _ pin: Data, kind: Kind = .verified, accountKey: AccountKey, vaultId: ObjectId, subjectUserId: ObjectId
    ) throws -> Data {
        let key = try Seal.open(pin, key: accountKey.wrapKey, label: kind.label, context: vaultId.bytes + subjectUserId.bytes)
        return try P256Codec.validatedPublicKey(key)
    }

    public enum Status: Sendable, Equatable {
        case matches
        /// "<name>'s security key changed": stop granting to / accepting grants from them.
        case keyChanged
    }

    /// Compares a pinned key with the user's currently published `identityPublicKey`.
    public static func status(pinnedPublicKey: Data, publishedPublicKey: Data) -> Status {
        Primitives.constantTimeEqual(pinnedPublicKey, publishedPublicKey) ? .matches : .keyChanged
    }
}
