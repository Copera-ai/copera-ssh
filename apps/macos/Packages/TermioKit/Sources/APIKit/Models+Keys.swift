import Foundation

// Mirrors `packages/common/src/contracts/keys.ts`. Binary fields are canonical base64url strings.

public struct APIDeviceGrant: Codable, Sendable, Equatable {
    public var approverPublicKey: String
    public var wrap: String

    public init(approverPublicKey: String, wrap: String) {
        self.approverPublicKey = approverPublicKey
        self.wrap = wrap
    }
}

public struct APIKeyBundle: Codable, Sendable, Equatable {
    public var identityPublicKey: String
    public var identityPrivateWrap: String
    public var recoveryWrap: String
    public var ownerProofHash: String
    public var createdAt: String

    public init(
        identityPublicKey: String,
        identityPrivateWrap: String,
        recoveryWrap: String,
        ownerProofHash: String,
        createdAt: String
    ) {
        self.identityPublicKey = identityPublicKey
        self.identityPrivateWrap = identityPrivateWrap
        self.recoveryWrap = recoveryWrap
        self.ownerProofHash = ownerProofHash
        self.createdAt = createdAt
    }
}

/// `PUT /keys/bundle` ✱ (first setup only).
public struct APIPutKeyBundleRequest: Codable, Sendable, Equatable {
    public var identityPublicKey: String
    public var identityPrivateWrap: String
    public var recoveryWrap: String
    public var ownerProofHash: String
    public var devicePublicKey: String
    public var deviceGrant: APIDeviceGrant

    public init(
        identityPublicKey: String,
        identityPrivateWrap: String,
        recoveryWrap: String,
        ownerProofHash: String,
        devicePublicKey: String,
        deviceGrant: APIDeviceGrant
    ) {
        self.identityPublicKey = identityPublicKey
        self.identityPrivateWrap = identityPrivateWrap
        self.recoveryWrap = recoveryWrap
        self.ownerProofHash = ownerProofHash
        self.devicePublicKey = devicePublicKey
        self.deviceGrant = deviceGrant
    }
}

/// `GET /keys/device`: the calling device's key and grant.
public struct APIDeviceKeys: Codable, Sendable, Equatable {
    public var deviceId: String
    public var publicKey: String?
    public var grant: APIDeviceGrant?

    public init(deviceId: String, publicKey: String?, grant: APIDeviceGrant?) {
        self.deviceId = deviceId
        self.publicKey = publicKey
        self.grant = grant
    }
}

/// `GET /users/:id/identity`.
public struct APIIdentity: Codable, Sendable, Equatable {
    public var userId: String
    public var identityPublicKey: String

    public init(userId: String, identityPublicKey: String) {
        self.userId = userId
        self.identityPublicKey = identityPublicKey
    }
}

/// `POST /keys/pairing` response.
public struct APICreatedPairing: Codable, Sendable, Equatable {
    public var id: String
    public var expiresAt: String

    public init(id: String, expiresAt: String) {
        self.id = id
        self.expiresAt = expiresAt
    }
}

/// `PairingStatus`. Unknown server values decode to ``unknown``.
public enum APIPairingStatus: String, Codable, Sendable, Equatable, CaseIterable {
    case pending
    case responded
    case revealed
    case approved
    case denied
    case expired
    case unknown

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// `PairingRequest` (also the SSE `pairing` payload).
public struct APIPairingRequest: Codable, Sendable, Equatable {
    public var id: String
    public var deviceId: String
    public var deviceName: String
    public var devicePublicKey: String
    public var commitment: String
    public var approverDeviceId: String?
    public var approverPublicKey: String?
    public var nonce: String?
    public var grant: APIDeviceGrant?
    public var status: APIPairingStatus
    public var expiresAt: String

    public init(
        id: String,
        deviceId: String,
        deviceName: String,
        devicePublicKey: String,
        commitment: String,
        approverDeviceId: String? = nil,
        approverPublicKey: String? = nil,
        nonce: String? = nil,
        grant: APIDeviceGrant? = nil,
        status: APIPairingStatus,
        expiresAt: String
    ) {
        self.id = id
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.devicePublicKey = devicePublicKey
        self.commitment = commitment
        self.approverDeviceId = approverDeviceId
        self.approverPublicKey = approverPublicKey
        self.nonce = nonce
        self.grant = grant
        self.status = status
        self.expiresAt = expiresAt
    }
}
