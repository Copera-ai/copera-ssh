import Foundation

// `docs/api.md`, "Session and devices". Dates stay RFC 3339 strings.

/// `DevicePlatform`. Unknown server values decode to ``unknown``.
public enum APIPlatform: String, Codable, Sendable, Equatable, CaseIterable {
    case macos
    case windows
    case web
    case unknown

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// `GET /session`: who this grant belongs to. One Copera workspace member per sign-in.
public struct APISession: Codable, Sendable, Equatable {
    /// The Copera workspace member id (24-hex ObjectId): the account of the E2E spec.
    public var userId: String
    public var workspaceId: String
    public var workspaceName: String
    public var name: String
    public var email: String
    /// Whether `PUT /keys/bundle` has run for this member.
    public var hasKeys: Bool
    /// The device bound to this grant; `nil` until `POST /devices`.
    public var deviceId: String?

    public init(
        userId: String, workspaceId: String, workspaceName: String, name: String, email: String, hasKeys: Bool,
        deviceId: String?
    ) {
        self.userId = userId
        self.workspaceId = workspaceId
        self.workspaceName = workspaceName
        self.name = name
        self.email = email
        self.hasKeys = hasKeys
        self.deviceId = deviceId
    }
}

/// `POST /devices`: binds this grant to a device. `deviceId` re-binds a device of the same
/// member whose old grant is dead (same Mac signing in again keeps its key grant).
public struct APIBindDeviceRequest: Codable, Sendable, Equatable {
    public var name: String
    public var platform: APIPlatform
    public var appVersion: String?
    public var deviceId: String?

    public init(name: String, platform: APIPlatform = .macos, appVersion: String? = nil, deviceId: String? = nil) {
        self.name = name
        self.platform = platform
        self.appVersion = appVersion
        self.deviceId = deviceId
    }

    /// This Mac's user-visible name, for ``name``.
    public static func defaultDeviceName() -> String {
        Host.current().localizedName ?? "Mac"
    }
}

public struct APIDevice: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var platform: APIPlatform
    public var appVersion: String?
    public var lastSeenAt: String
    public var createdAt: String
    /// The device of the session making this request.
    public var current: Bool
    /// Holds a device grant (can open the account's keys).
    public var hasGrant: Bool
    /// Bound to a live OAuth grant.
    public var signedIn: Bool

    public init(
        id: String,
        name: String,
        platform: APIPlatform,
        appVersion: String?,
        lastSeenAt: String,
        createdAt: String,
        current: Bool,
        hasGrant: Bool,
        signedIn: Bool
    ) {
        self.id = id
        self.name = name
        self.platform = platform
        self.appVersion = appVersion
        self.lastSeenAt = lastSeenAt
        self.createdAt = createdAt
        self.current = current
        self.hasGrant = hasGrant
        self.signedIn = signedIn
    }
}
