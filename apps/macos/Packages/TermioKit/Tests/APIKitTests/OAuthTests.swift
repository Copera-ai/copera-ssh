@testable import APIKit
import Foundation
import Synchronization
import Testing

// Sign in with Copera: PKCE, authorize URL, the loopback callback checks, and the whole flow.
// The loopback tests use a real listener on 127.0.0.1 (never the network); Copera itself is
// the per-test `MockServer`.

@Suite struct PKCETests {
    @Test func challengeMatchesRFC7636Vector() {
        #expect(CoperaOAuth.PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
            == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func randomTokensAre32BytesOfBase64URL() {
        let first = CoperaOAuth.randomToken()
        #expect(first.count == 43)
        #expect(first.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        #expect(first != CoperaOAuth.randomToken())
        let pkce = CoperaOAuth.PKCE.make()
        #expect(pkce.challenge == CoperaOAuth.PKCE.challenge(for: pkce.verifier))
    }

    @Test func authorizeURLCarriesEveryParameter() throws {
        let configuration = APIConfiguration(origin: URL(string: "https://api-dev.copera.ai"))
        let url = try #require(CoperaOAuth.authorizeURL(
            configuration: configuration, redirectURI: "http://127.0.0.1:5123/oauth/callback", state: "S", challenge: "C"
        ))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "https" && components.host == "api-dev.copera.ai" && components.path == "/oauth/authorize")
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items == [
            "response_type": "code", "client_id": "copera-ssh", "redirect_uri": "http://127.0.0.1:5123/oauth/callback",
            "state": "S", "code_challenge": "C", "code_challenge_method": "S256",
            "resource": "https://api-dev.copera.ai/ssh", "scope": "access_ssh",
        ])
        // The redirect URI is escaped, not passed raw.
        #expect(url.absoluteString.contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A5123%2Foauth%2Fcallback"))
    }

    @Test func configurationDerivesEverythingFromTheOrigin() throws {
        let configuration = APIConfiguration(origin: URL(string: "https://api.copera.ai/"))
        #expect(configuration.origin?.absoluteString == "https://api.copera.ai")
        #expect(configuration.baseURL?.absoluteString == "https://api.copera.ai/public/v1/ssh")
        #expect(configuration.oauthResource == "https://api.copera.ai/ssh")
        #expect(configuration.oauthURL("token")?.absoluteString == "https://api.copera.ai/oauth/token")
        #expect(APIConfiguration(origin: URL(string: "http://127.0.0.1:8081")).baseURL?.absoluteString
            == "http://127.0.0.1:8081/public/v1/ssh")
    }

    @Test(arguments: [
        "http://api.copera.ai", "https://api.copera.ai/api", "https://u:p@api.copera.ai", "https://api.copera.ai?x=1",
        "ftp://api.copera.ai", "https://api.copera.ai#f",
    ])
    func unsafeOriginsLeaveTheClientUnconfigured(raw: String) {
        #expect(APIConfiguration(origin: URL(string: raw)).origin == nil)
    }

    @Test func environmentOverridesThePlist() {
        let bundle = Bundle(for: MockURLProtocol.self)
        #expect(APIConfiguration.fromBundle(bundle, environment: [:]).origin == nil)
        let local = APIConfiguration.fromBundle(bundle, environment: ["TERMIO_API_BASE_URL": " http://127.0.0.1:8081 "])
        #expect(local.origin?.absoluteString == "http://127.0.0.1:8081")
    }
}

@Suite struct CallbackRequestHandlerTests {
    private let handler = CallbackRequestHandler(expectedHost: "127.0.0.1:5123", state: "good-state")

    private func head(
        _ target: String, method: String = "GET", host: [String] = ["127.0.0.1:5123"]
    ) -> HTTPRequestHead {
        HTTPRequestHead(method: method, target: target, headers: host.map { ("host", $0) })
    }

    @Test func validCodeAndErrorAreAccepted() {
        #expect(handler.decide(head("/oauth/callback?code=abc&state=good-state"), accepting: true) == .accept(.code("abc")))
        #expect(handler.decide(head("/oauth/callback?error=access_denied&state=good-state"), accepting: true)
            == .accept(.error("access_denied")))
        #expect(handler.decide(head("/oauth/callback?state=good-state&code=a%2Bb"), accepting: true) == .accept(.code("a+b")))
    }

    @Test func stateMismatchIsRejected() {
        for target in [
            "/oauth/callback?code=abc&state=bad-state!", "/oauth/callback?code=abc&state=good-statf",
            "/oauth/callback?code=abc", "/oauth/callback?code=abc&state=good-state&state=good-state",
            "/oauth/callback?code=abc&state=",
        ] {
            #expect(handler.decide(head(target), accepting: true) == .reject(status: 400), "\(target)")
        }
    }

    @Test func wrongHostIsRejected() {
        let target = "/oauth/callback?code=abc&state=good-state"
        for host in [["localhost:5123"], ["127.0.0.1:5124"], ["evil.example"], [], ["127.0.0.1:5123", "127.0.0.1:5123"]] {
            #expect(handler.decide(head(target, host: host), accepting: true) == .reject(status: 400), "\(host)")
        }
        #expect(handler.decide(head(target, host: ["127.0.0.1:5123".uppercased()]), accepting: true) == .accept(.code("abc")))
    }

    @Test func nonGetIsRejected() {
        for method in ["POST", "PUT", "HEAD", "get"] {
            #expect(handler.decide(head("/oauth/callback?code=abc&state=good-state", method: method), accepting: true)
                == .reject(status: 405))
        }
    }

    @Test func otherPathsAreNotFound() {
        #expect(handler.decide(head("/favicon.ico"), accepting: true) == .reject(status: 404))
        #expect(handler.decide(head("/oauth/callback/x?code=a&state=good-state"), accepting: true) == .reject(status: 404))
        #expect(handler.decide(head("http://evil/oauth/callback"), accepting: true) == .reject(status: 400))
    }

    @Test func ambiguousOutcomesAreRejected() {
        for target in [
            "/oauth/callback?code=a&error=b&state=good-state", "/oauth/callback?state=good-state",
            "/oauth/callback?code=&state=good-state", "/oauth/callback?code=a&code=b&state=good-state",
        ] {
            #expect(handler.decide(head(target), accepting: true) == .reject(status: 400), "\(target)")
        }
    }

    @Test func singleUseAnswersGone() {
        #expect(handler.decide(head("/oauth/callback?code=abc&state=good-state"), accepting: false) == .reject(status: 410))
        // A wrong state still says 400, so the gone answer leaks nothing to a guesser.
        #expect(handler.decide(head("/oauth/callback?code=abc&state=nope"), accepting: false) == .reject(status: 400))
    }

    @Test func requestHeadParsing() {
        let raw = Data("GET /oauth/callback?code=1 HTTP/1.1\r\nHost: 127.0.0.1:5123\r\nX-A:  b \r\n\r\nbody".utf8)
        let parsed = HTTPRequestHead.parse(raw)
        #expect(parsed?.method == "GET" && parsed?.target == "/oauth/callback?code=1")
        #expect(parsed?.values("host") == ["127.0.0.1:5123"] && parsed?.values("x-a") == ["b"])
        #expect(HTTPRequestHead.parse(Data("GET / HTTP/1.1\r\nHost: x\r\n".utf8)) == nil)
        #expect(HTTPRequestHead.parse(Data("GARBAGE\r\n\r\n".utf8)) == nil)
        #expect(HTTPRequestHead.parse(Data("GET / HTTP/1.1\r\nno-colon\r\n\r\n".utf8)) == nil)
    }

    @Test func pagesAreStaticAndLockedDown() throws {
        let page = try #require(String(bytes: CallbackResponse.page(.signedIn, appName: "Copera <SSH>"), encoding: .utf8))
        #expect(page.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(page.contains("Content-Security-Policy: default-src 'none'"))
        #expect(page.contains("Copera &lt;SSH&gt;") && !page.contains("<SSH>"))
        #expect(!page.contains("http://") && !page.contains("https://") && !page.contains("<script"))
    }
}

/// What the "browser" saw after following the redirect.
final class BrowserVisit: Sendable {
    private let result = Mutex<(status: Int, body: String)?>(nil)
    var value: (status: Int, body: String)? { result.withLock { $0 } }

    /// GETs `url` on a plain session (the loopback listener, never a mock) without blocking the caller.
    func follow(_ url: URL) {
        Task {
            let session = URLSession(configuration: .ephemeral)
            guard let (data, response) = try? await session.data(from: url) else { return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            result.withLock { $0 = (status, String(bytes: data, encoding: .utf8) ?? "") }
        }
    }

    func waitForAnswer() async throws -> (status: Int, body: String) {
        for _ in 0..<500 {
            if let value { return value }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CancellationError()
    }
}

/// Builds the callback URL Copera would redirect to, from the authorize URL the app opened.
func callbackURL(from authorize: URL, query: (_ state: String) -> String) -> URL? {
    let items = URLComponents(url: authorize, resolvingAgainstBaseURL: false)?.queryItems ?? []
    guard let redirect = items.first(where: { $0.name == "redirect_uri" })?.value,
          let state = items.first(where: { $0.name == "state" })?.value else { return nil }
    return URL(string: "\(redirect)?\(query(state))")
}
