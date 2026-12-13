import CryptoKit
import Foundation
import Security

/// This Mac's long-lived P-256 key-agreement key (§5.1): Secure Enclave when available,
/// software otherwise. Device grants wrap the MK to its public key.
public struct DeviceKey: Sendable {
    public enum Kind: String, Codable, Sendable {
        case secureEnclave
        case software
    }

    public let kind: Kind
    public let privateKey: any KeyAgreementPrivateKey
    /// What the keychain stores: the enclave's encrypted key blob (`dataRepresentation`, only
    /// usable on this Mac) or the raw software scalar.
    let persistentData: Data

    /// 65-byte public key.
    public var publicKeyData: Data { privateKey.p256PublicKey.x963Representation }

    public init(software key: P256.KeyAgreement.PrivateKey) {
        kind = .software
        privateKey = key
        persistentData = key.rawRepresentation
    }

    init(kind: Kind, persistentData: Data) throws {
        self.kind = kind
        self.persistentData = persistentData
        do {
            switch kind {
            case .secureEnclave:
                privateKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: persistentData)
            case .software:
                privateKey = try P256.KeyAgreement.PrivateKey(rawRepresentation: persistentData)
            }
        } catch {
            throw VaultCryptoError.invalidInput("stored device key is unusable")
        }
    }

    /// A new key, in the Secure Enclave when available and `preferSecureEnclave` is set
    /// (`AfterFirstUnlockThisDeviceOnly` + `.privateKeyUsage`), else a software key.
    public static func generate(preferSecureEnclave: Bool = true) throws -> DeviceKey {
        if preferSecureEnclave, SecureEnclave.isAvailable,
           let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, nil),
           let key = try? SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access) {
            return try DeviceKey(kind: .secureEnclave, persistentData: key.dataRepresentation)
        }
        return DeviceKey(software: P256.KeyAgreement.PrivateKey())
    }
}

/// What the server stores per device (§5.2): `{approverPublicKey: E_pub, wrap}`.
public struct DeviceGrant: Sendable, Equatable {
    /// The approver's ephemeral public key `E_pub` (65 bytes).
    public var approverPublicKey: Data
    /// `seal(grantKey, "device-grant", deviceId, MK)` (61 bytes).
    public var wrap: Data

    public init(approverPublicKey: Data, wrap: Data) {
        self.approverPublicKey = approverPublicKey
        self.wrap = wrap
    }

    /// A grant of MK to `devicePublicKey` with a fresh ephemeral (self-grant at setup or after
    /// the recovery path, §4.3 and §5.4). Pairing approvals go through ``PairingApprover``.
    public static func create(accountKey: AccountKey, deviceId: ObjectId, devicePublicKey: Data) throws -> DeviceGrant {
        try create(accountKey: accountKey, deviceId: deviceId, devicePublicKey: devicePublicKey, ephemeral: .generate(), nonce: AES.GCM.Nonce())
    }

    static func create(
        accountKey: AccountKey, deviceId: ObjectId, devicePublicKey: Data, ephemeral: EphemeralKey, nonce: AES.GCM.Nonce
    ) throws -> DeviceGrant {
        let approverPublicKey = ephemeral.publicKeyData
        let grantKey = try grantKey(
            secret: P256Codec.ecdh(ephemeral.privateKey, P256Codec.publicKey(devicePublicKey)),
            approverPublicKey: approverPublicKey, devicePublicKey: devicePublicKey
        )
        let wrap = try Seal.seal(accountKey.rawBytes, key: grantKey, label: .deviceGrant, context: deviceId.bytes, nonce: nonce)
        return DeviceGrant(approverPublicKey: approverPublicKey, wrap: wrap)
    }

    /// `grantKey = HKDF(ECDH, "device-grant", salt = E_pub ‖ devicePub)`.
    static func grantKey(secret: Data, approverPublicKey: Data, devicePublicKey: Data) throws -> SymmetricKey {
        Primitives.hkdf(secret, .deviceGrant, salt: approverPublicKey + devicePublicKey)
    }

    /// Opens a grant with `ECDH(devicePriv, approverPublicKey)`. Callers that paired must pass
    /// the `E_pub` they kept locally (``PairingRequester`` does). Run
    /// ``AccountKey/verify(bundle:userId:)`` on the result before storing it.
    public static func open(
        wrap: Data, approverPublicKey: Data, deviceKey: DeviceKey, deviceId: ObjectId
    ) throws -> AccountKey {
        try open(wrap: wrap, approverPublicKey: approverPublicKey, privateKey: deviceKey.privateKey, deviceId: deviceId)
    }

    static func open(
        wrap: Data, approverPublicKey: Data, privateKey: some KeyAgreementPrivateKey, deviceId: ObjectId
    ) throws -> AccountKey {
        let devicePublicKey = privateKey.p256PublicKey.x963Representation
        let grantKey = try grantKey(
            secret: P256Codec.ecdh(privateKey, P256Codec.publicKey(approverPublicKey)),
            approverPublicKey: approverPublicKey, devicePublicKey: devicePublicKey
        )
        return try AccountKey(bytes: Seal.open(wrap, key: grantKey, label: .deviceGrant, context: deviceId.bytes))
    }
}

/// The recovery-key path on a new device (§5.4): decode rk, open `recoveryWrap`, verify (§4.5)
/// and build the self-grant for `PUT /keys/device` ✱.
public enum RecoveryPath {
    public struct Result: Sendable {
        public let accountKey: AccountKey
        public let identityKey: IdentityKey
        public let deviceGrant: DeviceGrant
    }

    /// `checksum`/`invalidInput` = typo; `authentication` = wrong recovery key, or keys that
    /// do not belong to this account.
    public static func recover(
        recoveryKeyText: String, bundle: ServerKeyBundle, userId: ObjectId, deviceId: ObjectId, deviceKey: DeviceKey
    ) throws -> Result {
        let recoveryKey = try RecoveryKey(parsing: recoveryKeyText)
        let accountKey = try recoveryKey.unwrap(bundle.recoveryWrap, userId: userId)
        let identityKey = try accountKey.verify(bundle: bundle, userId: userId)
        let grant = try DeviceGrant.create(accountKey: accountKey, deviceId: deviceId, devicePublicKey: deviceKey.publicKeyData)
        return Result(accountKey: accountKey, identityKey: identityKey, deviceGrant: grant)
    }

    /// `PUT /keys/recovery` ✱: a new recovery key and its wrap. The old key stops working.
    public static func rotate(accountKey: AccountKey, userId: ObjectId) throws -> (recoveryKey: RecoveryKey, recoveryWrap: Data) {
        let recoveryKey = RecoveryKey.generate()
        return try (recoveryKey, recoveryKey.wrap(accountKey, userId: userId))
    }
}
