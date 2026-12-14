import Foundation

// "Sign in with Copera" (`docs/api.md`, "Sign in"): the same flow as Copera's other first-party
// desktop clients. System browser, loopback redirect on 127.0.0.1, PKCE S256, code exchange.

extension APIClient {
    /// Runs one browser sign-in and stores the grant. `openURL` opens the authorize URL in the
    /// system browser and returns false when it could not. Cancel the task to abandon the
    /// attempt; it also ends with ``CoperaOAuthError/timedOut`` after `timeout`.
    @discardableResult
    public func signIn(
        timeout: Duration = CoperaOAuth.attemptTimeout,
        openURL: @escaping @Sendable (URL) async -> Bool
    ) async throws -> CoperaAccount? {
        guard configuration.origin != nil else { throw APIClientError.notConfigured }
        let pkce = CoperaOAuth.PKCE.make()
        let state = CoperaOAuth.randomToken()
        let server = try await LoopbackCallbackServer.start(state: state)
        defer { server.stop() }
        let redirectURI = server.redirectURI
        guard let url = CoperaOAuth.authorizeURL(
            configuration: configuration, redirectURI: redirectURI, state: state, challenge: pkce.challenge
        ) else { throw APIClientError.notConfigured }
        guard await openURL(url) else { throw CoperaOAuthError.browserUnavailable }

        let callback = try await Self.withTimeout(timeout) { try await server.callback() }
        switch callback.outcome {
        case let .error(error):
            callback.reply(.denied)
            throw CoperaOAuthError.denied(error)
        case let .code(code):
            do {
                let grant = try await oauth.exchange(code: code, verifier: pkce.verifier, redirectURI: redirectURI)
                try tokenStore.save(grant.tokens)
                callback.reply(.signedIn)
                return grant.account
            } catch {
                callback.reply(.failed)
                throw error
            }
        }
    }

    /// Stores tokens minted elsewhere (DEBUG automation, local Copera dev tokens). The access
    /// token is assumed to live `expiresIn` seconds; a `401` refreshes it anyway.
    public func adoptTokens(accessToken: String, refreshToken: String, expiresIn: TimeInterval = 3600) throws {
        try tokenStore.save(AuthTokens(
            accessToken: accessToken, refreshToken: refreshToken, expiresAt: now().addingTimeInterval(expiresIn)
        ))
    }

    /// Unbinds this device (`DELETE /devices/current`) and revokes the refresh token, both
    /// best effort, then forgets the tokens. Never throws: signing out always works offline.
    public func signOut() async {
        guard let tokens = storedTokens() else { return }
        try? await sendEmpty(Request(method: "DELETE", path: "devices/current"))
        let refreshToken = storedTokens()?.refreshToken ?? tokens.refreshToken
        try? await oauth.revoke(token: refreshToken)
        try? tokenStore.clear()
    }

    /// Runs `operation`, throwing ``CoperaOAuthError/timedOut`` when it takes longer than `timeout`.
    static func withTimeout<T: Sendable>(
        _ timeout: Duration, _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask(operation: operation)
            group.addTask {
                try await Task.sleep(for: timeout)
                throw CoperaOAuthError.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }
}
