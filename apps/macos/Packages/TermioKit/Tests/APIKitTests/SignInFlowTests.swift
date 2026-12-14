@testable import APIKit
import CryptoKit
import Foundation
import Synchronization
import Testing

/// The whole browser sign-in against a real loopback listener and a mocked Copera.
@Suite struct SignInFlowTests {
    private func copera(tokenStatus: Int = 200) -> MockServer {
        MockServer { request in
            guard request.path == "/oauth/token" else { return apiError(request, status: 400, code: "NOT_FOUND") }
            guard tokenStatus == 200 else { return apiError(request, status: tokenStatus, code: "INVALID_GRANT") }
            return json(request, #"""
            {"access_token":"cp_oat_1","refresh_token":"cp_ort_1","expires_in":3600,"token_type":"Bearer",\#
            "scope":"access_ssh","account":{"name":"Ada","email":"ada@example.test","workspace_name":"Acme"}}
            """#)
        }
    }

    @Test func codeIsExchangedWithTheVerifierAndStored() async throws {
        let server = copera()
        let fixed = Date(timeIntervalSince1970: 2_000_000)
        let store = InMemoryTokenStore()
        let client = server.client(store: store, now: { fixed })
        let opened = Mutex<URL?>(nil)
        let browser = BrowserVisit()

        let account = try await client.signIn(timeout: .seconds(10)) { url in
            opened.withLock { $0 = url }
            guard let callback = callbackURL(from: url, query: { "code=the-code&state=\($0)" }) else { return false }
            browser.follow(callback)
            return true
        }

        #expect(account == CoperaAccount(name: "Ada", email: "ada@example.test", workspaceName: "Acme"))
        #expect(try store.load() == AuthTokens(
            accessToken: "cp_oat_1", refreshToken: "cp_ort_1", expiresAt: fixed.addingTimeInterval(3600)
        ))
        let authorize = try #require(opened.withLock { $0 })
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: authorize, resolvingAgainstBaseURL: false)?
            .queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let redirect = try #require(query["redirect_uri"])
        #expect(redirect.hasPrefix("http://127.0.0.1:") && redirect.hasSuffix("/oauth/callback"))

        let exchange = try #require(server.oauthRequests("token").first).formBody
        #expect(exchange["grant_type"] == "authorization_code")
        #expect(exchange["code"] == "the-code")
        #expect(exchange["client_id"] == "copera-ssh")
        #expect(exchange["redirect_uri"] == redirect)
        #expect(exchange["resource"] == server.origin.absoluteString + "/ssh")
        let verifier = try #require(exchange["code_verifier"])
        #expect(CoperaOAuth.PKCE.challenge(for: verifier) == query["code_challenge"])

        let answer = try await browser.waitForAnswer()
        #expect(answer.status == 200 && answer.body.contains("Signed in"))
        // The listener is gone once the attempt ends.
        let late = BrowserVisit()
        late.follow(try #require(URL(string: redirect + "?code=x&state=y")))
        try await Task.sleep(for: .milliseconds(200))
        #expect(late.value == nil)
    }

    @Test func browserDenialThrowsAndShowsTheCancelledPage() async throws {
        let server = copera()
        let store = InMemoryTokenStore()
        let browser = BrowserVisit()
        await #expect(throws: CoperaOAuthError.denied("access_denied")) {
            try await server.client(store: store).signIn(timeout: .seconds(10)) { url in
                guard let callback = callbackURL(from: url, query: { "error=access_denied&state=\($0)" }) else { return false }
                browser.follow(callback)
                return true
            }
        }
        #expect(try await browser.waitForAnswer().body.contains("cancelled"))
        #expect(try store.load() == nil)
        #expect(server.oauthRequests("token").isEmpty)
    }

    @Test func failedExchangeShowsTheFailedPage() async throws {
        let server = copera(tokenStatus: 400)
        let store = InMemoryTokenStore()
        let browser = BrowserVisit()
        await #expect(throws: CoperaOAuthError.http(operation: "exchange", status: 400)) {
            try await server.client(store: store).signIn(timeout: .seconds(10)) { url in
                guard let callback = callbackURL(from: url, query: { "code=c&state=\($0)" }) else { return false }
                browser.follow(callback)
                return true
            }
        }
        #expect(try await browser.waitForAnswer().body.contains("failed"))
        #expect(try store.load() == nil)
    }

    @Test func forgedCallbacksAreRefusedAndTheRealOneStillWins() async throws {
        let server = copera()
        let statuses = Mutex<[Int]>([])
        let browser = BrowserVisit()
        try await server.client(store: InMemoryTokenStore()).signIn(timeout: .seconds(10)) { url in
            guard let forged = callbackURL(from: url, query: { _ in "code=evil&state=guess" }),
                  let real = callbackURL(from: url, query: { "code=good&state=\($0)" }) else { return false }
            Task {
                let session = URLSession(configuration: .ephemeral)
                var post = URLRequest(url: real)
                post.httpMethod = "POST"
                for request in [URLRequest(url: forged), post] {
                    let status = try? await (session.data(for: request).1 as? HTTPURLResponse)?.statusCode
                    statuses.withLock { $0.append(status ?? 0) }
                }
                browser.follow(real)
            }
            return true
        }
        #expect(statuses.withLock { $0 } == [400, 405])
        #expect(server.oauthRequests("token").first?.formBody["code"] == "good")
        #expect(try await browser.waitForAnswer().status == 200)
    }

    @Test func secondCallbackIsGone() async throws {
        let server = MockServer { request in
            // Hold the exchange so the second callback arrives while the first one is being used.
            try await Task.sleep(for: .milliseconds(300))
            return json(request, tokenJSON(access: "a", refresh: "r"))
        }
        let second = Mutex<Int?>(nil)
        try await server.client(store: InMemoryTokenStore()).signIn(timeout: .seconds(10)) { url in
            guard let real = callbackURL(from: url, query: { "code=good&state=\($0)" }) else { return false }
            BrowserVisit().follow(real)
            Task {
                try? await Task.sleep(for: .milliseconds(100))
                let session = URLSession(configuration: .ephemeral)
                let status = try? await (session.data(from: real).1 as? HTTPURLResponse)?.statusCode
                second.withLock { $0 = status }
            }
            return true
        }
        #expect(second.withLock { $0 } == 410)
        #expect(server.oauthRequests("token").count == 1)
    }

    @Test func noBrowserAnswerTimesOut() async throws {
        let server = copera()
        await #expect(throws: CoperaOAuthError.timedOut) {
            try await server.client(store: InMemoryTokenStore()).signIn(timeout: .milliseconds(150)) { _ in true }
        }
        #expect(server.requests.isEmpty)
    }

    @Test func unopenableBrowserFailsAtOnce() async throws {
        let server = copera()
        await #expect(throws: CoperaOAuthError.browserUnavailable) {
            try await server.client(store: InMemoryTokenStore()).signIn(timeout: .seconds(10)) { _ in false }
        }
    }

    @Test func cancellingTheTaskAbandonsTheAttempt() async throws {
        let server = copera()
        let client = server.client(store: InMemoryTokenStore())
        let task = Task { try await client.signIn(timeout: .seconds(10)) { _ in true } }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func unconfiguredClientCannotSignIn() async {
        let client = APIClient(configuration: APIConfiguration(origin: nil), tokenStore: InMemoryTokenStore())
        await #expect(throws: APIClientError.notConfigured) { try await client.signIn(timeout: .seconds(1)) { _ in true } }
    }
}
