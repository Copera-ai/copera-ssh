@testable import APIKit
import Foundation
import Synchronization
import Testing

/// A token store that records saves and can fail them (persist-before-use checks).
final class RecordingTokenStore: TokenStore {
    private let inner: InMemoryTokenStore
    private let state = Mutex<(saves: [AuthTokens], failSaves: Bool)>(([], false))

    init(_ tokens: AuthTokens? = nil) { inner = InMemoryTokenStore(tokens) }

    var saves: [AuthTokens] { state.withLock { $0.saves } }
    func failSaves(_ value: Bool) { state.withLock { $0.failSaves = value } }

    func load() throws -> AuthTokens? { try inner.load() }
    func clear() throws { try inner.clear() }
    func save(_ tokens: AuthTokens) throws {
        struct SaveFailed: Error {}
        if state.withLock({ $0.failSaves }) { throw SaveFailed() }
        state.withLock { $0.saves.append(tokens) }
        try inner.save(tokens)
    }
}

extension AuthTokens {
    /// Access and refresh token, for comparisons that ignore the expiry.
    var pair: [String] { [accessToken, refreshToken] }
}

@Suite struct AuthRefreshTests {
    @Test func unauthorizedRefreshesOnceRotatesAndRetries() async throws {
        let server = MockServer { request in
            switch request.path {
            case "/oauth/token":
                return json(request, tokenJSON(access: "a2", refresh: "r2", expiresIn: 3600))
            case "/session" where request.bearer == "a2":
                return json(request, sessionInfoJSON)
            default:
                return apiError(request, status: 401, code: "UNAUTHORIZED")
            }
        }
        let fixed = Date(timeIntervalSince1970: 1_000_000)
        let store = InMemoryTokenStore(tokens("a1", "r1", expiresAt: fixed.addingTimeInterval(3000)))
        let client = server.client(store: store, now: { fixed })
        let session = try await client.currentSession()
        #expect(session.workspaceName == "Acme")
        let refresh = try #require(server.oauthRequests("token").first)
        #expect(server.oauthRequests("token").count == 1)
        #expect(refresh.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        #expect(refresh.bearer == nil)
        #expect(refresh.formBody == ["grant_type": "refresh_token", "refresh_token": "r1", "client_id": "copera-ssh"])
        #expect(server.requests(path: "session").map(\.bearer) == ["a1", "a2"])
        #expect(try store.load() == tokens("a2", "r2", expiresAt: fixed.addingTimeInterval(3600)))
    }

    @Test func refreshesAheadOfExpiry() async throws {
        let server = MockServer { request in
            request.path == "/oauth/token"
                ? json(request, tokenJSON(access: "a2", refresh: "r2"))
                : json(request, sessionInfoJSON)
        }
        let fixed = Date(timeIntervalSince1970: 1_000_000)
        // 59 s left: inside the 60 s leeway, so the request goes out with a fresh token.
        let store = InMemoryTokenStore(tokens("a1", "r1", expiresAt: fixed.addingTimeInterval(59)))
        let client = server.client(store: store, now: { fixed })
        _ = try await client.currentSession()
        #expect(server.oauthRequests("token").count == 1)
        #expect(server.requests(path: "session").map(\.bearer) == ["a2"])

        // 61 s left: no refresh.
        let later = MockServer { request in json(request, sessionInfoJSON) }
        let fresh = later.client(store: InMemoryTokenStore(tokens("b1", "s1", expiresAt: fixed.addingTimeInterval(61))), now: { fixed })
        _ = try await fresh.currentSession()
        #expect(later.oauthRequests("token").isEmpty)
        #expect(later.requests(path: "session").map(\.bearer) == ["b1"])
    }

    @Test func signingOutDuringARefreshWins() async throws {
        let store = InMemoryTokenStore(tokens("a1", "r1"))
        let server = MockServer { request in
            guard request.path == "/oauth/token" else { return apiError(request, status: 401, code: "UNAUTHORIZED") }
            try store.clear()
            return json(request, tokenJSON(access: "a2", refresh: "r2"))
        }
        await #expect(throws: APIClientError.notSignedIn) { try await server.client(store: store).currentSession() }
        #expect(try store.load() == nil)
    }

    @Test func concurrentRequestsShareOneRefresh() async throws {
        let server = MockServer { request in
            switch request.path {
            case "/oauth/token":
                try await Task.sleep(for: .milliseconds(50))
                return json(request, tokenJSON(access: "a2", refresh: "r2"))
            case "/session" where request.bearer == "a2":
                return json(request, sessionInfoJSON)
            default:
                return apiError(request, status: 401, code: "UNAUTHORIZED")
            }
        }
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        try await withThrowingTaskGroup(of: APISession.self) { group in
            for _ in 0..<10 { group.addTask { try await client.currentSession() } }
            for try await session in group { #expect(session.name == "A") }
        }
        // A second refresh would replay r1 and revoke the whole grant.
        #expect(server.oauthRequests("token").count == 1)
        #expect(server.oauthRequests("token").allSatisfy { $0.formBody["refresh_token"] == "r1" })
    }

    @Test func newPairIsPersistedBeforeItIsUsed() async throws {
        let store = RecordingTokenStore(tokens("a1", "r1"))
        let server = MockServer { request in
            switch request.path {
            case "/oauth/token":
                return json(request, tokenJSON(access: "a2", refresh: "r2"))
            case "/session" where request.bearer == "a2":
                // By the time a2 is sent anywhere, the store already holds it.
                #expect(store.saves.last?.accessToken == "a2")
                return json(request, sessionInfoJSON)
            default:
                return apiError(request, status: 401, code: "UNAUTHORIZED")
            }
        }
        _ = try await server.client(store: store).currentSession()
        #expect(store.saves.map(\.refreshToken) == ["r2"])
    }

    @Test func rotatedPairIsNeverUsedWhenSavingFails() async throws {
        let store = RecordingTokenStore(tokens("a1", "r1"))
        store.failSaves(true)
        let server = MockServer { request in
            request.path == "/oauth/token"
                ? json(request, tokenJSON(access: "a2", refresh: "r2"))
                : apiError(request, status: 401, code: "UNAUTHORIZED")
        }
        await #expect(throws: (any Error).self) { try await server.client(store: store).currentSession() }
        #expect(server.requests(path: "session").map(\.bearer) == ["a1"])
    }

    @Test(arguments: [400, 401, 403])
    func deadGrantSignsOutAndClearsTokens(status: Int) async throws {
        let store = InMemoryTokenStore(tokens("a1", "r1"))
        let signedOut = Counter()
        let server = MockServer { request in
            request.path == "/oauth/token"
                ? apiError(request, status: status, code: "INVALID_GRANT")
                : apiError(request, status: 401, code: "UNAUTHORIZED")
        }
        let client = server.client(store: store) { signedOut.increment() }
        await #expect(throws: APIClientError.notSignedIn) { try await client.vaults() }
        #expect(try store.load() == nil)
        #expect(signedOut.count == 1)
        #expect(!client.isSignedIn)
        await #expect(throws: APIClientError.notSignedIn) { try await client.vaults() }
        #expect(server.oauthRequests("token").count == 1)
    }

    @Test(arguments: [429, 500, 503])
    func transientRefreshFailureKeepsThePair(status: Int) async throws {
        let store = InMemoryTokenStore(tokens("a1", "r1"))
        let signedOut = Counter()
        let server = MockServer { request in
            request.path == "/oauth/token"
                ? apiError(request, status: status, code: "BUSY")
                : apiError(request, status: 401, code: "UNAUTHORIZED")
        }
        let client = server.client(store: store) { signedOut.increment() }
        await #expect(throws: CoperaOAuthError.http(operation: "refresh", status: status)) { try await client.vaults() }
        #expect(try store.load()?.pair == ["a1", "r1"])
        #expect(signedOut.count < 1)
    }

    @Test func deadGrantKeepsANewerSignIn() async throws {
        let store = InMemoryTokenStore(tokens("a1", "r1"))
        let server = MockServer { request in
            // A sign-in completed while this refresh was in flight.
            try store.save(tokens("n1", "nr1"))
            return apiError(request, status: 400, code: "INVALID_GRANT")
        }
        let client = server.client(store: store)
        await #expect(throws: APIClientError.notSignedIn) { try await client.refresher.refresh(after: "a1") }
        #expect(try store.load()?.pair == ["n1", "nr1"])
    }

    @Test func staleTokenSkipsTheServerWhenAlreadyRotated() async throws {
        let store = InMemoryTokenStore(tokens("a2", "r2"))
        let server = MockServer { request in
            Issue.record("unexpected request \(request.path)")
            return apiError(request, status: 500, code: "X")
        }
        let client = server.client(store: store)
        let fresh = try await client.refresher.refresh(after: "a1")
        #expect(fresh.accessToken == "a2")
    }

    @Test func invalidTokenResponseIsRejected() async throws {
        let store = InMemoryTokenStore(tokens("a1", "r1"))
        let server = MockServer { request in
            request.path == "/oauth/token"
                ? json(request, #"{"access_token":"a2","refresh_token":"r2","expires_in":3600,"token_type":"mac"}"#)
                : apiError(request, status: 401, code: "UNAUTHORIZED")
        }
        await #expect(throws: CoperaOAuthError.invalidResponse(operation: "refresh")) {
            try await server.client(store: store).currentSession()
        }
        #expect(try store.load()?.pair == ["a1", "r1"])
    }

    @Test func signedOutAndUnconfiguredClientsThrow() async throws {
        let server = MockServer { request in json(request, "[]") }
        await #expect(throws: APIClientError.notSignedIn) {
            try await server.client(store: InMemoryTokenStore()).vaults()
        }
        let unconfigured = APIClient(configuration: APIConfiguration(origin: nil), tokenStore: InMemoryTokenStore(tokens("a", "r")))
        await #expect(throws: APIClientError.notConfigured) { try await unconfigured.vaults() }
        #expect(server.requests.isEmpty)
    }

    @Test func transportErrorsAreWrapped() async throws {
        let server = MockServer { _ in throw URLError(.notConnectedToInternet) }
        let client = server.client(store: InMemoryTokenStore(tokens("a", "r")))
        await #expect {
            try await client.currentSession()
        } throws: { error in
            if case APIClientError.unreachable = error { return true }
            return false
        }
    }

    @Test func signOutUnbindsRevokesAndClears() async throws {
        let server = MockServer { request in
            switch request.path {
            case "/devices/current": return (httpResponse(request, status: 204), Data())
            case "/oauth/revoke": return json(request, "{}")
            default: return apiError(request, status: 400, code: "NOT_FOUND")
            }
        }
        let store = InMemoryTokenStore(tokens("a1", "r1"))
        let client = server.client(store: store)
        await client.signOut()
        #expect(server.requests(path: "devices/current").map(\.httpMethod) == ["DELETE"])
        #expect(server.requests(path: "devices/current").first?.bearer == "a1")
        #expect(server.oauthRequests("revoke").first?.formBody == ["token": "r1"])
        #expect(try store.load() == nil)
    }

    @Test func signOutClearsTokensEvenOffline() async throws {
        let server = MockServer { _ in throw URLError(.notConnectedToInternet) }
        let store = InMemoryTokenStore(tokens("a1", "r1"))
        await server.client(store: store).signOut()
        #expect(try store.load() == nil)
    }

    @Test func adoptTokensStoresThemWithAnHourOfLife() throws {
        let fixed = Date(timeIntervalSince1970: 1_000_000)
        let store = InMemoryTokenStore()
        let server = MockServer { request in json(request, "{}") }
        try server.client(store: store, now: { fixed }).adoptTokens(accessToken: "a", refreshToken: "r")
        #expect(try store.load() == tokens("a", "r", expiresAt: fixed.addingTimeInterval(3600)))
    }
}
