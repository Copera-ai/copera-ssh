import Foundation

// `docs/api-sharing.md`, "Verifications"; `docs/api.md`, "Directory".

public enum APIVerificationStatus: String, LenientStringEnum {
    case pending, accepted, responded, revealed, completed, declined, cancelled, expired, unknown

    /// Still running (not completed, declined, cancelled or expired).
    public var isOpen: Bool { [.pending, .accepted, .responded, .revealed].contains(self) }
}

/// The optional security-code check between two members of a shared vault. The initiator plays
/// the E2E "owner" role, the responder the "invitee" role; `id` is the `inviteId` of the spec.
public struct APIVerification: Codable, Sendable, Equatable {
    public var id: String
    public var vaultId: String
    public var vaultName: String
    public var initiatorId: String
    public var initiatorName: String
    public var responderId: String
    public var responderName: String
    public var initiatorPublicKey: String
    public var responderPublicKey: String?
    /// Starts at 1, + 1 on every reset. `respond`, `reveal` and `confirm` carry it.
    public var round: Int
    public var commitment: String?
    public var initiatorNonce: String?
    public var responderNonce: String?
    public var initiatorConfirmed: Bool
    public var responderConfirmed: Bool
    public var status: APIVerificationStatus
    public var createdAt: String
    public var expiresAt: String
    public var roundExpiresAt: String?

    public init(
        id: String, vaultId: String, vaultName: String, initiatorId: String, initiatorName: String,
        responderId: String, responderName: String, initiatorPublicKey: String, responderPublicKey: String? = nil,
        round: Int = 1, commitment: String? = nil, initiatorNonce: String? = nil, responderNonce: String? = nil,
        initiatorConfirmed: Bool = false, responderConfirmed: Bool = false, status: APIVerificationStatus,
        createdAt: String, expiresAt: String, roundExpiresAt: String? = nil
    ) {
        self.id = id
        self.vaultId = vaultId
        self.vaultName = vaultName
        self.initiatorId = initiatorId
        self.initiatorName = initiatorName
        self.responderId = responderId
        self.responderName = responderName
        self.initiatorPublicKey = initiatorPublicKey
        self.responderPublicKey = responderPublicKey
        self.round = round
        self.commitment = commitment
        self.initiatorNonce = initiatorNonce
        self.responderNonce = responderNonce
        self.initiatorConfirmed = initiatorConfirmed
        self.responderConfirmed = responderConfirmed
        self.status = status
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.roundExpiresAt = roundExpiresAt
    }
}

/// `GET /verifications`: open ones and those that ended in the last 7 days, newest first.
public struct APIVerifications: Codable, Sendable, Equatable {
    public var incoming: [APIVerification]
    public var outgoing: [APIVerification]

    public init(incoming: [APIVerification], outgoing: [APIVerification]) {
        self.incoming = incoming
        self.outgoing = outgoing
    }
}

/// An active, non-guest member of the caller's workspace.
public struct APIDirectoryMember: Codable, Sendable, Equatable {
    public var userId: String
    public var name: String
    public var email: String
    public var hasKeys: Bool

    public init(userId: String, name: String, email: String, hasKeys: Bool) {
        self.userId = userId
        self.name = name
        self.email = email
        self.hasKeys = hasKeys
    }
}

/// A Copera team the caller can see.
public struct APIDirectoryTeam: Codable, Sendable, Equatable {
    public var teamId: String
    public var name: String
    /// Active, non-guest participants.
    public var memberCount: Int

    public init(teamId: String, name: String, memberCount: Int) {
        self.teamId = teamId
        self.name = name
        self.memberCount = memberCount
    }
}

/// One page of a cursor-paged list. `nextCursor == nil` = last page.
public struct APIPage<Item: Codable & Sendable & Equatable>: Codable, Sendable, Equatable {
    public var items: [Item]
    public var nextCursor: String?

    public init(items: [Item], nextCursor: String?) {
        self.items = items
        self.nextCursor = nextCursor
    }
}
