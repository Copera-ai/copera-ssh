import Foundation

/// Single-flight token refresh shared by every request and the SSE stream.
///
/// Copera rotates refresh tokens and treats a replayed one as theft (the whole grant dies, no
/// grace window). So: one refresh at a time, and the new pair is persisted **before** anyone
/// uses it. A crash between the server answer and the save signs this Mac out (keys and cache
/// stay; one browser round trip recovers).
actor TokenRefresher {
    /// Refresh this long before the access token expires.
    static let leeway: TimeInterval = 60

    private let tokenStore: any TokenStore
    private let oauth: CoperaOAuthHTTP
    private let onSignedOut: (@Sendable () -> Void)?
    private let now: @Sendable () -> Date
    private var inFlight: Task<AuthTokens, any Error>?

    init(
        tokenStore: any TokenStore, oauth: CoperaOAuthHTTP, onSignedOut: (@Sendable () -> Void)?,
        now: @escaping @Sendable () -> Date
    ) {
        self.tokenStore = tokenStore
        self.oauth = oauth
        self.onSignedOut = onSignedOut
        self.now = now
    }

    /// Tokens to send now: refreshed first when the access token expires within ``leeway``.
    func validTokens() async throws -> AuthTokens {
        guard let tokens = try tokenStore.load() else { throw APIClientError.notSignedIn }
        if tokens.expiresAt.timeIntervalSince(now()) > Self.leeway { return tokens }
        return try await refresh(after: tokens.accessToken)
    }

    /// Returns tokens newer than `staleAccessToken`, refreshing if nobody has yet.
    /// Throws ``APIClientError/notSignedIn`` when the grant is dead (tokens cleared,
    /// `onSignedOut` called) and passes transient failures through (tokens kept).
    func refresh(after staleAccessToken: String?) async throws -> AuthTokens {
        if let inFlight { return try await inFlight.value }
        let task = Task { [tokenStore, oauth, onSignedOut] in
            guard let current = try tokenStore.load() else { throw APIClientError.notSignedIn }
            // An earlier refresh already rotated the tokens.
            if let staleAccessToken, current.accessToken != staleAccessToken { return current }
            let grant: CoperaGrant
            do {
                grant = try await oauth.refresh(refreshToken: current.refreshToken)
            } catch CoperaOAuthError.grantRevoked {
                // Only forget the grant we tried: a sign-in may have stored a new one meanwhile.
                if (try? tokenStore.load())?.refreshToken == current.refreshToken { try? tokenStore.clear() }
                onSignedOut?()
                throw APIClientError.notSignedIn
            }
            // Signing out (or in again) meanwhile wins over the answer to an older pair.
            // A store that cannot be read now says nothing: the old pair is dead, so keep the new one.
            let stored: AuthTokens?
            do { stored = try tokenStore.load() } catch { stored = current }
            guard let latest = stored else { throw APIClientError.notSignedIn }
            if latest.refreshToken != current.refreshToken { return latest }
            // Persist before use: if this throws, the rotated token is never sent anywhere.
            try tokenStore.save(grant.tokens)
            return grant.tokens
        }
        inFlight = task
        defer { inFlight = nil }
        return try await task.value
    }
}
