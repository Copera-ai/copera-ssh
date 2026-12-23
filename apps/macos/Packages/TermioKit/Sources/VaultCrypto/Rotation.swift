import CryptoKit
import Foundation

/// Vault creation (§6.3).
public enum VaultSetup {
    public struct Result: Sendable {
        public let vaultId: ObjectId
        public let vaultKey: VaultKey
        /// Self-grant for `POST /vaults` ✱.
        public let grant: VaultGrant
    }

    /// New vault id (standard ObjectId), VK at `keyVersion` 1 and the owner's self-grant.
    public static func create(
        owner: IdentityKey, ownerId: ObjectId, using random: some RandomSource = SystemRandom()
    ) throws -> Result {
        let vaultId = ObjectId.generate(using: random)
        let vaultKey = try VaultKey.generate(keyVersion: 1, using: random)
        let grant = try VaultGrant.create(
            vaultKey: vaultKey, vaultId: vaultId, granter: owner, granterId: ownerId, memberId: ownerId, memberPublicKey: owner.publicKeyData
        )
        return Result(vaultId: vaultId, vaultKey: vaultKey, grant: grant)
    }
}

/// Rotation on member removal (docs/E2E.md §9.2): every live item is re-sealed from its raw
/// padded bytes (never re-parsed, so unknown kinds and fields survive) and every remaining
/// member gets a new grant.
public enum VaultRotation {
    /// A remaining member and the key the owner pinned for them (own IK for the owner).
    public struct Recipient: Sendable {
        public var userId: ObjectId
        public var publicKey: Data

        public init(userId: ObjectId, publicKey: Data) {
            self.userId = userId
            self.publicKey = publicKey
        }

        /// The member's key from the owner's `memberPin` (§7.5).
        public static func pinned(
            userId: ObjectId, memberPin: Data, accountKey: AccountKey, vaultId: ObjectId
        ) throws -> Recipient {
            try Recipient(userId: userId, publicKey: Pin.open(memberPin, accountKey: accountKey, vaultId: vaultId, subjectUserId: userId))
        }
    }

    public struct Result: Sendable {
        public let vaultKey: VaultKey
        /// Same order as the input items.
        public let items: [SealedItem]
        /// Same order as the recipients.
        public let grants: [VaultGrant]
    }

    /// Re-seals one item under `newCipher` with a fresh nonce. The plaintext is byte identical before
    /// and after, also when it is not a valid item.
    public static func reseal(_ item: SealedItem, from oldCipher: ItemCipher, to newCipher: ItemCipher) throws -> SealedItem {
        try reseal(item, from: oldCipher, to: newCipher, nonce: AES.GCM.Nonce())
    }

    static func reseal(_ item: SealedItem, from oldCipher: ItemCipher, to newCipher: ItemCipher, nonce: AES.GCM.Nonce) throws -> SealedItem {
        guard oldCipher.vaultId == newCipher.vaultId else { throw VaultCryptoError.invalidInput("rotation across vaults") }
        return try newCipher.sealBytes(oldCipher.openBytes(item).data, itemId: item.id, nonce: nonce)
    }

    /// Steps 2–4: generates VK' at `current.keyVersion + 1`, re-seals every live item and grants
    /// every remaining recipient (include the owner). Fails on the first item that `current` did not seal.
    public static func rotate( // swiftlint:disable:this function_parameter_count
        vaultId: ObjectId, current: VaultKey, liveItems: [SealedItem], recipients: [Recipient],
        owner: IdentityKey, ownerId: ObjectId, using random: some RandomSource = SystemRandom()
    ) throws -> Result {
        let next = try VaultKey.generate(keyVersion: current.keyVersion + 1, using: random)
        return try rotate(
            vaultId: vaultId, current: current, next: next, liveItems: liveItems, recipients: recipients, owner: owner, ownerId: ownerId,
            nonces: { AES.GCM.Nonce() }, ephemerals: { .generate() }
        )
    }

    // swiftlint:disable:next function_parameter_count
    static func rotate(
        vaultId: ObjectId, current: VaultKey, next: VaultKey, liveItems: [SealedItem], recipients: [Recipient],
        owner: IdentityKey, ownerId: ObjectId, nonces: () -> AES.GCM.Nonce, ephemerals: () -> EphemeralKey
    ) throws -> Result {
        guard next.keyVersion == current.keyVersion + 1 else { throw VaultCryptoError.invalidInput("keyVersion must increase by one") }
        let oldCipher = ItemCipher(vaultId: vaultId, vaultKey: current)
        let newCipher = ItemCipher(vaultId: vaultId, vaultKey: next)
        let items = try liveItems.map { try reseal($0, from: oldCipher, to: newCipher, nonce: nonces()) }
        let grants = try recipients.map { recipient in
            try VaultGrant.create(
                vaultKey: next, vaultId: vaultId, granter: owner, granterId: ownerId,
                memberId: recipient.userId, memberPublicKey: recipient.publicKey, ephemeral: ephemerals(), nonce: nonces()
            )
        }
        return Result(vaultKey: next, items: items, grants: grants)
    }
}
