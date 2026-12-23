import APIKit
import Foundation
import TermioCore
import VaultCrypto

/// Conversions between the API's base64url/ObjectId strings and the crypto types.
enum Codec {
    static func bytes(_ text: String?, _ what: String) throws -> Data {
        guard let text, let data = Data(base64URL: text) else { throw SyncError.malformedServerData(what) }
        return data
    }

    static func objectId(_ text: String) throws -> ObjectId {
        do { return try ObjectId(text) } catch { throw SyncError.malformedServerData("id") }
    }

    static func itemId(_ id: ItemID) -> ItemId {
        // swiftlint:disable:next force_try - both are 16 bytes by construction
        try! ItemId(bytes: Data(id.bytes))
    }

    static func vaultObjectId(_ id: VaultID) throws -> ObjectId { try objectId(id.rawValue) }

    static func vaultGrant(_ grant: APIVaultGrant) throws -> VaultGrant {
        try VaultGrant(
            userId: objectId(grant.userId), keyVersion: grant.keyVersion, granterId: objectId(grant.granterId),
            ephemeralPublicKey: bytes(grant.ephemeralPublicKey, "grant key"), wrap: bytes(grant.wrap, "grant wrap")
        )
    }

    static func apiGrant(_ grant: VaultGrant) -> APIVaultGrant {
        APIVaultGrant(
            userId: grant.userId.string, keyVersion: grant.keyVersion, granterId: grant.granterId.string,
            ephemeralPublicKey: grant.ephemeralPublicKey.base64URLString, wrap: grant.wrap.base64URLString
        )
    }

    static func deviceGrant(_ grant: APIDeviceGrant) throws -> DeviceGrant {
        try DeviceGrant(approverPublicKey: bytes(grant.approverPublicKey, "device grant key"), wrap: bytes(grant.wrap, "device grant"))
    }

    static func apiDeviceGrant(_ grant: DeviceGrant) -> APIDeviceGrant {
        APIDeviceGrant(approverPublicKey: grant.approverPublicKey.base64URLString, wrap: grant.wrap.base64URLString)
    }

    static func bundle(_ bundle: APIKeyBundle) throws -> ServerKeyBundle {
        try ServerKeyBundle(
            identityPublicKey: bytes(bundle.identityPublicKey, "identity key"),
            identityPrivateWrap: bytes(bundle.identityPrivateWrap, "identity wrap"),
            recoveryWrap: bytes(bundle.recoveryWrap, "recovery wrap"),
            ownerProofHash: bytes(bundle.ownerProofHash, "owner proof hash")
        )
    }

    static func vault(_ info: APIVault) -> Vault? {
        guard let id = VaultID(info.id) else { return nil }
        return Vault(id: id, name: info.name, kind: info.kind == .personal ? .personal : .shared)
    }
}

/// Item plaintext ↔ the `TermioCore` document map. Documents are compared by field, never as bytes.
enum ItemCodec {
    typealias Document = [String: TermioCore.JSONValue]

    static func seal(_ document: Document, itemId: ItemID, cipher: ItemCipher) throws -> Data {
        let plaintext = try ItemPlaintext(object: ItemJSON.object(document))
        do {
            return try cipher.seal(plaintext, itemId: Codec.itemId(itemId)).blob
        } catch VaultCryptoError.padding {
            throw SyncError.itemTooLarge
        }
    }

    static func open(_ blob: Data, itemId: ItemID, keyVersion: Int, cipher: ItemCipher) throws -> Document {
        let plaintext = try cipher.open(SealedItem(id: Codec.itemId(itemId), keyVersion: keyVersion, blob: blob))
        return ItemJSON.document(plaintext.object)
    }

    /// nil without a version, without its key, or when it does not open or is not an item.
    static func open(_ version: SealedVersion?, itemId: ItemID, vaultId: VaultID, keys: [Int: VaultKey]) -> Document? {
        guard let version, let key = keys[version.keyVersion], let vault = try? Codec.vaultObjectId(vaultId) else { return nil }
        return try? open(version.blob, itemId: itemId, keyVersion: version.keyVersion, cipher: ItemCipher(vaultId: vault, vaultKey: key))
    }

    /// What was sealed, whatever it says; nil when the key is not here or did not seal it.
    static func openBytes(_ version: SealedVersion, itemId: ItemID, vaultId: VaultID, keys: [Int: VaultKey]) -> SecretBytes? {
        guard let key = keys[version.keyVersion], let vault = try? Codec.vaultObjectId(vaultId) else { return nil }
        let sealed = SealedItem(id: Codec.itemId(itemId), keyVersion: version.keyVersion, blob: version.blob)
        return try? ItemCipher(vaultId: vault, vaultKey: key).openBytes(sealed)
    }
}

/// Per-top-level-field merge (`docs/plan.md` §4.6, `docs/E2E.md` §8.2): every field the local
/// edit changed relative to the common base wins; every other field comes from the server.
/// Unknown fields take part like any other, so nothing a newer client wrote is lost.
enum ItemMerge {
    static func merge(base: ItemCodec.Document?, local: ItemCodec.Document, remote: ItemCodec.Document) -> ItemCodec.Document {
        let base = base ?? [:]
        var result = remote
        for key in Set(local.keys).union(base.keys) where local[key] != base[key] {
            result[key] = local[key]
        }
        return result
    }
}
