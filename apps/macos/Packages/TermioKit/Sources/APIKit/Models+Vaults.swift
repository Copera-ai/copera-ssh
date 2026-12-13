import Foundation

// Mirrors `packages/common/src/contracts/vaults.ts`.

/// `VaultKind`. Unknown server values decode to ``unknown``.
public enum APIVaultKind: String, Codable, Sendable, Equatable, CaseIterable {
    case personal
    case shared
    case unknown

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// `VaultRole`. Unknown server values decode to ``unknown``.
public enum APIRole: String, Codable, Sendable, Equatable, CaseIterable {
    case owner
    case editor
    case viewer
    case unknown

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public struct APIVaultGrant: Codable, Sendable, Equatable {
    public var userId: String
    public var keyVersion: Int
    public var granterId: String
    public var ephemeralPublicKey: String
    public var wrap: String

    public init(userId: String, keyVersion: Int, granterId: String, ephemeralPublicKey: String, wrap: String) {
        self.userId = userId
        self.keyVersion = keyVersion
        self.granterId = granterId
        self.ephemeralPublicKey = ephemeralPublicKey
        self.wrap = wrap
    }
}

public struct APIMember: Codable, Sendable, Equatable {
    public var userId: String
    public var email: String
    public var name: String
    public var role: APIRole
    /// Null before the user's key setup.
    public var identityPublicKey: String?
    public var joinedAt: String
    /// Only in the caller's own record.
    public var grant: APIVaultGrant?
    /// Only to that member (own record).
    public var ownerPin: String?
    /// Only to the owner.
    public var memberPin: String?

    public init(
        userId: String,
        email: String,
        name: String,
        role: APIRole,
        identityPublicKey: String? = nil,
        joinedAt: String,
        grant: APIVaultGrant? = nil,
        ownerPin: String? = nil,
        memberPin: String? = nil
    ) {
        self.userId = userId
        self.email = email
        self.name = name
        self.role = role
        self.identityPublicKey = identityPublicKey
        self.joinedAt = joinedAt
        self.grant = grant
        self.ownerPin = ownerPin
        self.memberPin = memberPin
    }
}

public struct APIVault: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var kind: APIVaultKind
    public var ownerId: String
    public var keyVersion: Int
    public var changeSeq: Int
    public var rotationPending: Bool
    public var memberCount: Int
    public var createdAt: String
    public var updatedAt: String
    /// The caller's own member record.
    public var me: APIMember

    public init(
        id: String,
        name: String,
        kind: APIVaultKind,
        ownerId: String,
        keyVersion: Int,
        changeSeq: Int,
        rotationPending: Bool,
        memberCount: Int,
        createdAt: String,
        updatedAt: String,
        me: APIMember
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.ownerId = ownerId
        self.keyVersion = keyVersion
        self.changeSeq = changeSeq
        self.rotationPending = rotationPending
        self.memberCount = memberCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.me = me
    }
}

/// `POST /vaults` ✱
public struct APICreateVaultRequest: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var kind: APIVaultKind
    public var grant: APIVaultGrant

    public init(id: String, name: String, kind: APIVaultKind, grant: APIVaultGrant) {
        self.id = id
        self.name = name
        self.kind = kind
        self.grant = grant
    }
}

/// `POST /vaults/:id/members/:userId/grant` ✱
public struct APIGrantMemberRequest: Codable, Sendable, Equatable {
    public var inviteId: String
    public var grant: APIVaultGrant
    public var memberPin: String

    public init(inviteId: String, grant: APIVaultGrant, memberPin: String) {
        self.inviteId = inviteId
        self.grant = grant
        self.memberPin = memberPin
    }
}

public struct APIRotateItem: Codable, Sendable, Equatable {
    public var id: String
    public var baseRev: Int
    public var blob: String

    public init(id: String, baseRev: Int, blob: String) {
        self.id = id
        self.baseRev = baseRev
        self.blob = blob
    }
}

/// `POST /vaults/:id/rotate` ✱
public struct APIRotateVaultRequest: Codable, Sendable, Equatable {
    public var fromKeyVersion: Int
    public var keyVersion: Int
    public var removeUserIds: [String]
    public var grants: [APIVaultGrant]
    public var items: [APIRotateItem]

    public init(
        fromKeyVersion: Int,
        keyVersion: Int,
        removeUserIds: [String],
        grants: [APIVaultGrant],
        items: [APIRotateItem]
    ) {
        self.fromKeyVersion = fromKeyVersion
        self.keyVersion = keyVersion
        self.removeUserIds = removeUserIds
        self.grants = grants
        self.items = items
    }
}

public struct APIRotateVaultResponse: Codable, Sendable, Equatable {
    public var keyVersion: Int
    public var changeSeq: Int

    public init(keyVersion: Int, changeSeq: Int) {
        self.keyVersion = keyVersion
        self.changeSeq = changeSeq
    }
}
