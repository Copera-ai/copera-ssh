import Foundation

// `docs/api-sharing.md`: vaults, access, members, grants, pins, rotation.

/// A string enum whose unknown server values decode to ``unknown`` (forward compatibility).
public protocol LenientStringEnum: RawRepresentable, Codable, Sendable, Equatable, CaseIterable where RawValue == String {
    static var unknown: Self { get }
}

extension LenientStringEnum {
    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public enum APIVaultKind: String, LenientStringEnum {
    case personal, shared, unknown
}

/// Effective role in a vault, highest first.
public enum APIRole: String, LenientStringEnum {
    case owner, manager, editor, viewer, unknown

    /// Owner or manager: may change access, grant, rotate.
    public var isManagerOrAbove: Bool { self == .owner || self == .manager }
    /// May write items.
    public var canWrite: Bool { self == .owner || self == .manager || self == .editor }
}

/// `pending` = no grant yet; `active` = holds the vault key at the current `keyVersion`.
public enum APIMemberState: String, LenientStringEnum {
    case pending, active, unknown
}

public enum APIPrincipalType: String, LenientStringEnum {
    case user, team, unknown
}

/// Pin kind: the label the pin is sealed under (`docs/E2E-vaults.md` §7.5).
public enum APIPinKind: String, LenientStringEnum {
    case verified, tofu, unknown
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

/// The caller's pin about one member.
public struct APIPin: Codable, Sendable, Equatable {
    public var kind: APIPinKind
    /// `b64(94)`.
    public var pin: String
    public var updatedAt: String

    public init(kind: APIPinKind, pin: String, updatedAt: String) {
        self.kind = kind
        self.pin = pin
        self.updatedAt = updatedAt
    }
}

/// Why a person is a member: a direct `user` entry or a team.
public struct APISource: Codable, Sendable, Equatable {
    public var principalType: APIPrincipalType
    public var principalId: String
    public var name: String
    public var role: APIRole

    public init(principalType: APIPrincipalType, principalId: String, name: String, role: APIRole) {
        self.principalType = principalType
        self.principalId = principalId
        self.name = name
        self.role = role
    }
}

public struct APIMember: Codable, Sendable, Equatable {
    public var userId: String
    public var name: String
    public var email: String
    public var role: APIRole
    public var state: APIMemberState
    public var sources: [APISource]
    /// `nil`: no key bundle yet ("Not set up yet").
    public var identityPublicKey: String?
    public var joinedAt: String
    public var grantedAt: String?
    /// Only in the caller's own record.
    public var grant: APIVaultGrant?
    /// The caller's pin about this member; `nil` in the caller's own record.
    public var pin: APIPin?

    public init(
        userId: String, name: String, email: String, role: APIRole, state: APIMemberState = .active,
        sources: [APISource] = [], identityPublicKey: String? = nil, joinedAt: String, grantedAt: String? = nil,
        grant: APIVaultGrant? = nil, pin: APIPin? = nil
    ) {
        self.userId = userId
        self.name = name
        self.email = email
        self.role = role
        self.state = state
        self.sources = sources
        self.identityPublicKey = identityPublicKey
        self.joinedAt = joinedAt
        self.grantedAt = grantedAt
        self.grant = grant
        self.pin = pin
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
    /// Members in any state.
    public var memberCount: Int
    /// Members waiting for a grant.
    public var pendingCount: Int
    public var createdAt: String
    public var updatedAt: String
    /// The caller's own member record.
    public var me: APIMember

    public init(
        id: String, name: String, kind: APIVaultKind, ownerId: String, keyVersion: Int, changeSeq: Int,
        rotationPending: Bool, memberCount: Int, pendingCount: Int = 0, createdAt: String, updatedAt: String,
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
        self.pendingCount = pendingCount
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

/// One access principal of a shared vault.
public struct APIAccessEntry: Codable, Sendable, Equatable {
    public var principalType: APIPrincipalType
    public var principalId: String
    public var name: String
    public var role: APIRole
    /// Teams: active non-guest participants; users: `nil`.
    public var memberCount: Int?
    public var addedBy: String
    public var addedAt: String

    public init(
        principalType: APIPrincipalType, principalId: String, name: String, role: APIRole, memberCount: Int? = nil,
        addedBy: String, addedAt: String
    ) {
        self.principalType = principalType
        self.principalId = principalId
        self.name = name
        self.role = role
        self.memberCount = memberCount
        self.addedBy = addedBy
        self.addedAt = addedAt
    }
}

/// `PUT /vaults/:id/access` ✱
public struct APIPutAccessRequest: Codable, Sendable, Equatable {
    public var principalType: APIPrincipalType
    public var principalId: String
    public var role: APIRole

    public init(principalType: APIPrincipalType, principalId: String, role: APIRole) {
        self.principalType = principalType
        self.principalId = principalId
        self.role = role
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

/// `POST /vaults/:id/rotate` ✱. `grants` ∪ `pendingUserIds` = exactly the active members.
public struct APIRotateVaultRequest: Codable, Sendable, Equatable {
    public var fromKeyVersion: Int
    public var keyVersion: Int
    public var grants: [APIVaultGrant]
    /// Active members whose identity key changed: set back to `pending` (no grant).
    public var pendingUserIds: [String]
    public var items: [APIRotateItem]

    public init(
        fromKeyVersion: Int, keyVersion: Int, grants: [APIVaultGrant], pendingUserIds: [String] = [],
        items: [APIRotateItem]
    ) {
        self.fromKeyVersion = fromKeyVersion
        self.keyVersion = keyVersion
        self.grants = grants
        self.pendingUserIds = pendingUserIds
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
