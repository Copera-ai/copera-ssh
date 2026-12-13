import Foundation

// Mirrors `packages/common/src/contracts/{auth,devices}.ts`. Dates stay RFC 3339 strings.

/// `DevicePlatform`. Unknown server values decode to ``unknown``.
public enum APIPlatform: String, Codable, Sendable, Equatable, CaseIterable {
    case macos
    case web
    case unknown

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public struct APIUser: Codable, Sendable, Equatable {
    public var id: String
    public var email: String
    public var name: String
    /// Whether `PUT /keys/bundle` has run for this account.
    public var hasKeys: Bool
    public var createdAt: String

    public init(id: String, email: String, name: String, hasKeys: Bool, createdAt: String) {
        self.id = id
        self.email = email
        self.name = name
        self.hasKeys = hasKeys
        self.createdAt = createdAt
    }
}

/// Response of register, login and refresh.
public struct APIAuthSession: Codable, Sendable, Equatable {
    public var user: APIUser
    public var accessToken: String
    public var refreshToken: String
    /// Access token lifetime in seconds.
    public var expiresIn: Int
    public var deviceId: String

    public init(user: APIUser, accessToken: String, refreshToken: String, expiresIn: Int, deviceId: String) {
        self.user = user
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresIn = expiresIn
        self.deviceId = deviceId
    }

    var tokens: AuthTokens {
        AuthTokens(accessToken: accessToken, refreshToken: refreshToken, deviceId: deviceId, userId: user.id)
    }
}

/// `POST /auth/register`. `deviceId` is the last session's device id (a hint).
public struct APIRegisterRequest: Codable, Sendable, Equatable {
    public var email: String
    public var password: String
    public var name: String
    public var deviceName: String
    public var platform: APIPlatform
    public var appVersion: String?
    public var deviceId: String?

    public init(
        email: String,
        password: String,
        name: String,
        deviceName: String,
        platform: APIPlatform = .macos,
        appVersion: String? = nil,
        deviceId: String? = nil
    ) {
        self.email = email
        self.password = password
        self.name = name
        self.deviceName = deviceName
        self.platform = platform
        self.appVersion = appVersion
        self.deviceId = deviceId
    }
}

/// `POST /auth/login`. `deviceId` is the last session's device id (a hint).
public struct APILoginRequest: Codable, Sendable, Equatable {
    public var email: String
    public var password: String
    public var deviceName: String
    public var platform: APIPlatform
    public var appVersion: String?
    public var deviceId: String?

    public init(
        email: String,
        password: String,
        deviceName: String,
        platform: APIPlatform = .macos,
        appVersion: String? = nil,
        deviceId: String? = nil
    ) {
        self.email = email
        self.password = password
        self.deviceName = deviceName
        self.platform = platform
        self.appVersion = appVersion
        self.deviceId = deviceId
    }

    /// This Mac's user-visible name, for ``deviceName``.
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
    /// Has at least one active session.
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
