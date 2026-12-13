import CryptoKit
import Foundation

/// The account key MK (256 bits, one per account) and its HKDF subkeys (docs/E2E.md §3).
/// CryptoKit zeroes `SymmetricKey` storage when it is released.
public struct AccountKey: Sendable, CustomStringConvertible {
    let key: SymmetricKey
    /// `HKDF(MK, "wrap")`: seals the identity private key and the member pins.
    let wrapKey: SymmetricKey
    /// `HKDF(MK, "owner-proof")`, sent as `X-Key-Proof: b64url(ownerProof)` on ✱ routes.
    public let ownerProof: Data

    public init(bytes: Data) throws {
        key = try Primitives.symmetricKey(bytes, "account key")
        wrapKey = Primitives.hkdf(key, .wrap)
        ownerProof = Primitives.hkdf(key, .ownerProof).rawBytes
    }

    public static func generate(using random: some RandomSource = SystemRandom()) -> AccountKey {
        // swiftlint:disable:next force_try - 32 bytes by construction
        try! AccountKey(bytes: random.bytes(VaultCrypto.keySize))
    }

    /// `SHA-256(ownerProof)`: what the server stores.
    public var ownerProofHash: Data { Primitives.sha256(ownerProof) }

    /// `X-Key-Proof` header value.
    public var ownerProofHeader: String { ownerProof.base64URLString }

    /// Raw MK bytes, for the keychain (``KeyStore``) and sealing only. Never log them.
    public var rawBytes: Data { key.rawBytes }

    public var description: String { "AccountKey(redacted)" }

    /// §4.5: verifies a freshly unwrapped MK against the server bundle and opens the identity
    /// key. Any failure means "keys do not belong to this account" and is reported as
    /// `authentication`: discard the MK and store nothing.
    public func verify(bundle: ServerKeyBundle, userId: ObjectId) throws -> IdentityKey {
        guard Primitives.constantTimeEqual(ownerProofHash, bundle.ownerProofHash) else { throw VaultCryptoError.authentication }
        let identity = try IdentityKey.unwrap(bundle.identityPrivateWrap, accountKey: self, userId: userId)
        guard Primitives.constantTimeEqual(identity.publicKeyData, bundle.identityPublicKey) else {
            throw VaultCryptoError.authentication
        }
        return identity
    }
}

/// The account identity key IK (software P-256, §3). Public on the server; the scalar is
/// sealed under wrapKey and lives in memory only.
public struct IdentityKey: Sendable, CustomStringConvertible {
    let privateKey: P256.KeyAgreement.PrivateKey

    init(privateKey: P256.KeyAgreement.PrivateKey) {
        self.privateKey = privateKey
    }

    public static func generate() -> IdentityKey {
        IdentityKey(privateKey: P256.KeyAgreement.PrivateKey())
    }

    /// 65-byte public key (`identityPublicKey`).
    public var publicKeyData: Data { privateKey.publicKey.x963Representation }

    public var description: String { "IdentityKey(public: \(publicKeyData.base64URLString))" }

    /// `identityPrivateWrap = seal(wrapKey, "identity-private", userId, d)` (61 bytes).
    public func wrap(accountKey: AccountKey, userId: ObjectId) throws -> Data {
        try Seal.seal(privateKey.rawRepresentation, key: accountKey.wrapKey, label: .identityPrivate, context: userId.bytes)
    }

    func wrap(accountKey: AccountKey, userId: ObjectId, nonce: AES.GCM.Nonce) throws -> Data {
        try Seal.seal(privateKey.rawRepresentation, key: accountKey.wrapKey, label: .identityPrivate, context: userId.bytes, nonce: nonce)
    }

    public static func unwrap(_ wrap: Data, accountKey: AccountKey, userId: ObjectId) throws -> IdentityKey {
        let scalar = try Seal.open(wrap, key: accountKey.wrapKey, label: .identityPrivate, context: userId.bytes)
        return try IdentityKey(privateKey: P256Codec.privateKey(scalar: scalar))
    }
}

/// `GET /keys/bundle` (§12.1), binary fields decoded from base64url by the caller.
public struct ServerKeyBundle: Sendable, Equatable {
    public var identityPublicKey: Data
    public var identityPrivateWrap: Data
    public var recoveryWrap: Data
    public var ownerProofHash: Data

    public init(identityPublicKey: Data, identityPrivateWrap: Data, recoveryWrap: Data, ownerProofHash: Data) {
        self.identityPublicKey = identityPublicKey
        self.identityPrivateWrap = identityPrivateWrap
        self.recoveryWrap = recoveryWrap
        self.ownerProofHash = ownerProofHash
    }
}

/// `PUT /keys/bundle` body (§4.3, §12.1): the server bundle plus this device's key and grant.
public struct KeyBundleUpload: Sendable, Equatable {
    public var bundle: ServerKeyBundle
    public var devicePublicKey: Data
    public var deviceGrant: DeviceGrant
}

/// Account setup on the first device (§4.3). Holds every new secret in memory: show
/// ``recoveryKey`` once, store ``accountKey`` in the ``KeyStore`` after the upload succeeds.
public struct AccountSetup: Sendable {
    public let accountKey: AccountKey
    public let recoveryKey: RecoveryKey
    public let identityKey: IdentityKey
    /// Body of `PUT /keys/bundle`; send it with `X-Key-Proof: accountKey.ownerProofHeader`.
    public let upload: KeyBundleUpload

    /// Steps 1–3: generates MK, rk and IK and seals them for `userId`, with a self-grant to
    /// `deviceKey` (fresh ephemeral, §5.2).
    public static func create(
        userId: ObjectId, deviceId: ObjectId, deviceKey: DeviceKey, using random: some RandomSource = SystemRandom()
    ) throws -> AccountSetup {
        let accountKey = AccountKey.generate(using: random)
        let recoveryKey = RecoveryKey.generate(using: random)
        let identityKey = IdentityKey.generate()
        let bundle = try ServerKeyBundle(
            identityPublicKey: identityKey.publicKeyData,
            identityPrivateWrap: identityKey.wrap(accountKey: accountKey, userId: userId),
            recoveryWrap: recoveryKey.wrap(accountKey, userId: userId),
            ownerProofHash: accountKey.ownerProofHash
        )
        let grant = try DeviceGrant.create(accountKey: accountKey, deviceId: deviceId, devicePublicKey: deviceKey.publicKeyData)
        return AccountSetup(
            accountKey: accountKey, recoveryKey: recoveryKey, identityKey: identityKey,
            upload: KeyBundleUpload(bundle: bundle, devicePublicKey: deviceKey.publicKeyData, deviceGrant: grant)
        )
    }

    /// Step 4: the 4 distinct group indexes (0…12, ascending) the user must re-type.
    public static func confirmationGroups(using random: some RandomSource = SystemRandom()) -> [Int] {
        var groups = Set<Int>()
        while groups.count < 4 {
            let byte = random.bytes(1)[0]
            // Rejection sampling keeps the choice uniform over 13 groups.
            if byte < 13 * 19 { groups.insert(Int(byte) % 13) }
        }
        return groups.sorted()
    }
}
