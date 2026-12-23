@testable import APIKit
import Foundation
import Testing

/// Requests that carry credentials go to one place, and a failure says whether they left.
@Suite struct RequestGuardTests {
    private func redirectingServer() -> MockServer {
        MockServer { request in
            if request.path == "/elsewhere" { return json(request, sessionInfoJSON) }
            var target = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            target.path = "\(MockServer.apiPrefix)/elsewhere"
            return (httpResponse(request, status: 307, headers: ["Location": target.string!]), Data())
        }
    }

    @Test func aRequestDoesNotFollowARedirect() async throws {
        let server = redirectingServer()
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        await #expect(throws: (any Error).self) { try await client.currentSession() }
        #expect(server.requests(path: "elsewhere").isEmpty)
        #expect(server.requests(path: "session").count == 1)
    }

    @Test func theEventStreamDoesNotFollowARedirect() async throws {
        let server = redirectingServer()
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        let listener = Task { for await _ in client.syncEvents() {} }
        while server.requests.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        listener.cancel()
        #expect(server.requests(path: "elsewhere").isEmpty)
    }

    @Test(arguments: [URLError.Code.cannotConnectToHost, .notConnectedToInternet, .cannotFindHost])
    func aRequestWithoutAConnectionNeverReachedTheServer(_ code: URLError.Code) async throws {
        let server = MockServer { _ in throw URLError(code) }
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        do {
            _ = try await client.currentSession()
            Issue.record("expected an error")
        } catch APIClientError.unreachable {}
    }

    @Test(arguments: [URLError.Code.networkConnectionLost, .timedOut])
    func aConnectionThatBreaksMayHaveDeliveredTheRequest(_ code: URLError.Code) async throws {
        let server = MockServer { _ in throw URLError(code) }
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        do {
            _ = try await client.currentSession()
            Issue.record("expected an error")
        } catch APIClientError.transport {}
    }
}
