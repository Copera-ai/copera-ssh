import Foundation

/// `ApiError.code` (`packages/common/src/contracts/errors.ts`). Unknown or
/// missing codes decode to ``unknown``.
public enum APIErrorCode: String, Sendable, Codable, CaseIterable {
    case validationError = "VALIDATION_ERROR"
    case unauthorized = "UNAUTHORIZED"
    case invalidCredentials = "INVALID_CREDENTIALS"
    case invalidSession = "INVALID_SESSION"
    case sessionExpired = "SESSION_EXPIRED"
    case refreshRace = "REFRESH_RACE"
    case registrationClosed = "REGISTRATION_CLOSED"
    case emailTaken = "EMAIL_TAKEN"
    case wrongPassword = "WRONG_PASSWORD"
    case forbidden = "FORBIDDEN"
    case notFound = "NOT_FOUND"
    case rateLimited = "RATE_LIMITED"
    case invalidKeyProof = "INVALID_KEY_PROOF"
    case keysExist = "KEYS_EXIST"
    case keysNotSetUp = "KEYS_NOT_SET_UP"
    case invalidKey = "INVALID_KEY"
    case pairingState = "PAIRING_STATE"
    case pairingExpired = "PAIRING_EXPIRED"
    case commitmentMismatch = "COMMITMENT_MISMATCH"
    case vaultExists = "VAULT_EXISTS"
    case personalVaultExists = "PERSONAL_VAULT_EXISTS"
    case personalVault = "PERSONAL_VAULT"
    case invalidGrant = "INVALID_GRANT"
    case ownerOnly = "OWNER_ONLY"
    case readOnly = "READ_ONLY"
    case alreadyMember = "ALREADY_MEMBER"
    case userNotFound = "USER_NOT_FOUND"
    case inviteState = "INVITE_STATE"
    case inviteExpired = "INVITE_EXPIRED"
    case versionConflict = "VERSION_CONFLICT"
    case keyVersionMismatch = "KEY_VERSION_MISMATCH"
    case rotationMismatch = "ROTATION_MISMATCH"
    case limitExceeded = "LIMIT_EXCEEDED"
    case writeConflict = "WRITE_CONFLICT"
    case unknown

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// One stale item of a batch / rotate `VERSION_CONFLICT`.
public struct APIRevConflict: Codable, Sendable, Equatable {
    public var id: String
    public var rev: Int

    public init(id: String, rev: Int) {
        self.id = id
        self.rev = rev
    }
}

/// A non-2xx answer from the API.
public struct APIError: Error, Sendable, Equatable {
    public var status: Int
    public var code: APIErrorCode
    public var message: String
    /// `VERSION_CONFLICT` on a single item: its current rev (0 = absent).
    public var rev: Int?
    /// `KEY_VERSION_MISMATCH`: the vault's current keyVersion.
    public var keyVersion: Int?
    /// `VERSION_CONFLICT` on batch / rotate.
    public var conflicts: [APIRevConflict]?
    /// Parsed `Retry-After` header (seconds), on any non-2xx that carries one.
    public var retryAfter: TimeInterval?

    public init(
        status: Int,
        code: APIErrorCode = .unknown,
        message: String = "",
        rev: Int? = nil,
        keyVersion: Int? = nil,
        conflicts: [APIRevConflict]? = nil,
        retryAfter: TimeInterval? = nil
    ) {
        self.status = status
        self.code = code
        self.message = message
        self.rev = rev
        self.keyVersion = keyVersion
        self.conflicts = conflicts
        self.retryAfter = retryAfter
    }

    /// Builds the error from an HTTP status, its body and its headers.
    static func from(status: Int, body: Data, retryAfterHeader: String?, now: Date = Date()) -> APIError {
        let decoded = try? JSONDecoder().decode(Body.self, from: body)
        return APIError(
            status: status,
            code: decoded?.code ?? .unknown,
            message: decoded?.message ?? HTTPURLResponse.localizedString(forStatusCode: status),
            rev: decoded?.rev,
            keyVersion: decoded?.keyVersion,
            conflicts: decoded?.conflicts,
            retryAfter: retryAfterHeader.flatMap { RetryAfter.parse($0, now: now) }
        )
    }

    private struct Body: Decodable {
        var message: String?
        var code: APIErrorCode?
        var rev: Int?
        var keyVersion: Int?
        var conflicts: [APIRevConflict]?

        enum CodingKeys: CodingKey { case message, code, rev, keyVersion, conflicts }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // Fastify may send `message` as an array for validation errors: be lenient.
            message = try? container.decodeIfPresent(String.self, forKey: .message)
            code = try? container.decodeIfPresent(APIErrorCode.self, forKey: .code)
            rev = try? container.decodeIfPresent(Int.self, forKey: .rev)
            keyVersion = try? container.decodeIfPresent(Int.self, forKey: .keyVersion)
            conflicts = try? container.decodeIfPresent([APIRevConflict].self, forKey: .conflicts)
        }
    }
}

/// Errors thrown by ``APIClient`` besides ``APIError``.
public enum APIClientError: Error, Equatable, Sendable {
    /// ``APIConfiguration/baseURL`` is `nil`.
    case notConfigured
    /// No tokens stored, or the refresh token was rejected: sign in again.
    case notSignedIn
    /// The response was not HTTP or could not be decoded.
    case invalidResponse(String)
    /// The request never got an HTTP answer (`URLError`).
    case transport(String)
}

/// `Retry-After`: delta-seconds or an HTTP date.
enum RetryAfter {
    static func parse(_ value: String, now: Date = Date()) -> TimeInterval? {
        let value = value.trimmingCharacters(in: .whitespaces)
        if let seconds = Int(value) { return TimeInterval(max(seconds, 0)) }
        guard let date = httpDate().date(from: value) else { return nil }
        return max(date.timeIntervalSince(now), 0)
    }

    private static func httpDate() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }
}
