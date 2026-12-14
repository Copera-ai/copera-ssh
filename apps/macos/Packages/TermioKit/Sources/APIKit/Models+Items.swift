import Foundation

// `docs/api.md`, "Items and sync" and "Events".

public struct APIItemEnvelope: Codable, Sendable, Equatable {
    public var id: String
    public var vaultId: String
    public var rev: Int
    public var seq: Int
    public var keyVersion: Int
    /// `nil` for tombstones.
    public var blob: String?
    public var deleted: Bool
    public var updatedAt: String

    public init(
        id: String,
        vaultId: String,
        rev: Int,
        seq: Int,
        keyVersion: Int,
        blob: String?,
        deleted: Bool,
        updatedAt: String
    ) {
        self.id = id
        self.vaultId = vaultId
        self.rev = rev
        self.seq = seq
        self.keyVersion = keyVersion
        self.blob = blob
        self.deleted = deleted
        self.updatedAt = updatedAt
    }
}

/// `GET /vaults/:id/changes`.
public struct APIChanges: Codable, Sendable, Equatable {
    public var items: [APIItemEnvelope]
    /// Pass back as `cursor`; every seq ≤ it was delivered in full.
    public var cursor: Int
    public var hasMore: Bool

    public init(items: [APIItemEnvelope], cursor: Int, hasMore: Bool) {
        self.items = items
        self.cursor = cursor
        self.hasMore = hasMore
    }
}

/// `PUT /vaults/:id/items/:itemId`. `baseRev` 0 = create.
public struct APIPutItemRequest: Codable, Sendable, Equatable {
    public var baseRev: Int
    public var keyVersion: Int
    public var blob: String

    public init(baseRev: Int, keyVersion: Int, blob: String) {
        self.baseRev = baseRev
        self.keyVersion = keyVersion
        self.blob = blob
    }
}

/// One op of `POST /vaults/:id/items/batch`: deleted ops carry `blob: null`
/// (encoded explicitly: the server requires the key), live ops a blob.
public struct APIBatchOp: Codable, Sendable, Equatable {
    public var id: String
    public var baseRev: Int
    public var blob: String?
    public var deleted: Bool

    public init(id: String, baseRev: Int, blob: String?, deleted: Bool) {
        self.id = id
        self.baseRev = baseRev
        self.blob = blob
        self.deleted = deleted
    }

    private enum CodingKeys: String, CodingKey { case id, baseRev, blob, deleted }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(baseRev, forKey: .baseRev)
        try container.encode(blob, forKey: .blob)
        try container.encode(deleted, forKey: .deleted)
    }
}

public struct APIBatchRequest: Codable, Sendable, Equatable {
    public var keyVersion: Int
    public var ops: [APIBatchOp]

    public init(keyVersion: Int, ops: [APIBatchOp]) {
        self.keyVersion = keyVersion
        self.ops = ops
    }
}

public struct APIBatchResponse: Codable, Sendable, Equatable {
    public var changeSeq: Int
    public var items: [APIItemEnvelope]

    public init(changeSeq: Int, items: [APIItemEnvelope]) {
        self.changeSeq = changeSeq
        self.items = items
    }
}

/// SSE `membership.reason`. Unknown server values decode to ``unknown``.
public enum APIMembershipReason: String, Codable, Sendable, Equatable, CaseIterable {
    case created
    case updated
    case deleted
    case accessChanged = "access-changed"
    case memberAdded = "member-added"
    case grantNeeded = "grant-needed"
    case memberGranted = "member-granted"
    case memberRemoved = "member-removed"
    case memberLeft = "member-left"
    case roleChanged = "role-changed"
    case pinUpdated = "pin-updated"
    case rotated
    case ownerChanged = "owner-changed"
    case unknown

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}
