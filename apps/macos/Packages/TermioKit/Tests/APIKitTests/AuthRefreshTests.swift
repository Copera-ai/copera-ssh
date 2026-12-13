@testable import APIKit
import Foundation
import Synchronization
import Testing

@Suite struct AuthRefreshTests {
    @Test func loginSendsDeviceAndStoresTokens() async throws {
        let server = MockServer { request in
            #expect(request.path == "/api/auth/login")
            #expect(request.bearer == nil)
            let body = request.jsonBody
            #expect(body["platform"] as? String == "macos")
            #expect(body["deviceName"] as? String == "Mac Studio")
            #expect(body["deviceId"] as? String == "d0")
            #expect(body["appVersion"] as? String == "1.2.3")
            return json(request, sessionJSON(access: "a1", refresh: "r1", deviceId: "d9"))
        }
        let store = InMemoryTokenStore()
        let client = server.client(store: store)
        let request = APILoginRequest(email: "a@b.c", password: "pw", deviceName: "Mac Studio", appVersion: "1.2.3", deviceId: "d0")
        let session = try await client.login(request)
        #expect(session.deviceId == "d9")
        #expect(try store.load() == AuthTokens(accessToken: "a1", refreshToken: "r1", deviceId: "d9", userId: "u1"))
        #expect(client.isSignedIn)
    }

    @Test func loginOmitsAbsentOptionalFields() async throws {
        let server = MockServer { request in
            #expect(request.jsonBody["deviceId"] == nil)
            #expect(request.jsonBody["appVersion"] == nil)
            return json(request, status: 201, sessionJSON(access: "a1", refresh: "r1"))
        }
        let client = server.client(store: InMemoryTokenStore())
        _ = try await client.register(APIRegisterRequest(email: "a@b.c", password: "0123456789", name: "A", deviceName: "Mac"))
        #expect(server.requests(path: "auth/register").count == 1)
    }

    @Test func invalidCredentialsDoesNotRefresh() async throws {
        let server = MockServer { request in
            apiError(request, status: 401, code: "INVALID_CREDENTIALS")
        }
        let client = server.client(store: InMemoryTokenStore())
        let error = await #expect(throws: APIError.self) {
            try await client.login(APILoginRequest(email: "a@b.c", password: "x", deviceName: "Mac"))
        }
        #expect(error?.code == .invalidCredentials)
        #expect(server.requests(path: "auth/refresh").isEmpty)
    }

    @Test func logoutClearsTokensEvenWhenTheCallFails() async throws {
        let server = MockServer { request in
            apiError(request, status: 500, code: "BOOM")
        }
        let store = InMemoryTokenStore(tokens("a1", "r1"))
        let client = server.client(store: store)
        try await client.logout()
        #expect(try store.load() == nil)
        #expect(client.storedTokens() == nil)
        #expect(server.requests(path: "auth/logout").first?.bearer == "a1")
    }

    @Test func unauthorizedRefreshesOnceAndRetries() async throws {
        let server = MockServer { request in
            switch request.path {
            case "/api/auth/refresh":
                #expect(request.jsonBody["refreshToken"] as? String == "r1")
                return json(request, sessionJSON(access: "a2", refresh: "r2"))
            case "/api/me" where request.bearer == "a2":
                return json(request, userJSON)
            default:
                return apiError(request, status: 401, code: "SESSION_EXPIRED")
            }
        }
        let store = InMemoryTokenStore(tokens("a1", "r1"))
        let client = server.client(store: store)
        let user = try await client.me()
        #expect(user.id == "u1")
        #expect(server.requests(path: "auth/refresh").count == 1)
        #expect(server.requests(path: "me").map(\.bearer) == ["a1", "a2"])
        #expect(try store.load() == tokens("a2", "r2"))
    }

    @Test func concurrentUnauthorizedRequestsShareOneRefresh() async throws {
        let server = MockServer { request in
            switch request.path {
            case "/api/auth/refresh":
                try await Task.sleep(for: .milliseconds(50))
                return json(request, sessionJSON(access: "a2", refresh: "r2"))
            case "/api/me" where request.bearer == "a2":
                return json(request, userJSON)
            default:
                return apiError(request, status: 401, code: "SESSION_EXPIRED")
            }
        }
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        try await withThrowingTaskGroup(of: APIUser.self) { group in
            for _ in 0..<10 { group.addTask { try await client.me() } }
            for try await user in group { #expect(user.id == "u1") }
        }
        #expect(server.requests(path: "auth/refresh").count == 1)
    }

    @Test func refreshRaceUsesTheNewerStoredToken() async throws {
        let store = InMemoryTokenStore(tokens("a1", "r1"))
        let server = MockServer { request in
            switch request.path {
            case "/api/auth/refresh":
                // Another caller rotated r1 a moment ago and stored the result.
                try store.save(tokens("a2", "r2"))
                return apiError(request, status: 409, code: "REFRESH_RACE")
            case "/api/me" where request.bearer == "a2":
                return json(request, userJSON)
            default:
                return apiError(request, status: 401, code: "SESSION_EXPIRED")
            }
        }
        let client = server.client(store: store)
        _ = try await client.me()
        #expect(server.requests(path: "auth/refresh").count == 1)
        #expect(server.requests(path: "me").map(\.bearer) == ["a1", "a2"])
    }

    @Test func refreshRaceWaitsForTheWinnerToStore() async throws {
        let store = InMemoryTokenStore(tokens("a1", "r1"))
        let server = MockServer { request in
            switch request.path {
            case "/api/auth/refresh":
                Task {
                    try? await Task.sleep(for: .milliseconds(30))
                    try? store.save(tokens("a2", "r2"))
                }
                return apiError(request, status: 409, code: "REFRESH_RACE")
            case "/api/me" where request.bearer == "a2":
                return json(request, userJSON)
            default:
                return apiError(request, status: 401, code: "SESSION_EXPIRED")
            }
        }
        _ = try await server.client(store: store).me()
        #expect(server.requests(path: "auth/refresh").count == 1)
    }

    @Test func refreshRaceGivesUpWhenNoNewerTokenAppears() async throws {
        let store = InMemoryTokenStore(tokens("a1", "r1"))
        let server = MockServer { request in
            request.path == "/api/auth/refresh"
                ? apiError(request, status: 409, code: "REFRESH_RACE")
                : apiError(request, status: 401, code: "SESSION_EXPIRED")
        }
        let error = await #expect(throws: APIError.self) { try await server.client(store: store).me() }
        #expect(error?.code == .refreshRace)
        #expect(try store.load() == tokens("a1", "r1"))
    }

    @Test func rejectedRefreshSignsOut() async throws {
        let store = InMemoryTokenStore(tokens("a1", "r1"))
        let signedOut = Counter()
        let server = MockServer { request in
            request.path == "/api/auth/refresh"
                ? apiError(request, status: 401, code: "INVALID_SESSION")
                : apiError(request, status: 401, code: "SESSION_EXPIRED")
        }
        let client = server.client(store: store) { signedOut.increment() }
        await #expect(throws: APIClientError.notSignedIn) { try await client.vaults() }
        #expect(try store.load() == nil)
        #expect(signedOut.count == 1)
        #expect(!client.isSignedIn)
        await #expect(throws: APIClientError.notSignedIn) { try await client.vaults() }
    }

    @Test func staleTokenSkipsTheServerWhenAlreadyRotated() async throws {
        let store = InMemoryTokenStore(tokens("a2", "r2"))
        let server = MockServer { request in
            Issue.record("unexpected request \(request.path)")
            return apiError(request, status: 500, code: "X")
        }
        let client = server.client(store: store)
        let fresh = try await client.refresher.refresh(after: "a1", client: client)
        #expect(fresh == tokens("a2", "r2"))
    }

    @Test func signedOutAndUnconfiguredClientsThrow() async throws {
        let server = MockServer { request in json(request, "[]") }
        await #expect(throws: APIClientError.notSignedIn) {
            try await server.client(store: InMemoryTokenStore()).vaults()
        }
        let unconfigured = APIClient(configuration: APIConfiguration(baseURL: nil), tokenStore: InMemoryTokenStore(tokens("a", "r")))
        await #expect(throws: APIClientError.notConfigured) { try await unconfigured.vaults() }
        #expect(server.requests.isEmpty)
    }

    @Test func transportErrorsAreWrapped() async throws {
        let server = MockServer { _ in throw URLError(.notConnectedToInternet) }
        let client = server.client(store: InMemoryTokenStore(tokens("a", "r")))
        await #expect {
            try await client.me()
        } throws: { error in
            if case APIClientError.transport = error { return true }
            return false
        }
    }
}
