@testable import APIKit
import Foundation
import Synchronization
import Testing

@Suite struct ServerSentEventParserTests {
    private func parse(_ text: String) -> [ServerSentEvent] {
        var parser = ServerSentEventParser()
        return parser.consume(Array(text.utf8))
    }

    @Test func crlfCommentsAndMultilineData() {
        let events = parse("retry: 3000\r\n\r\n: ping\r\n\r\nevent: vault\r\ndata: {\"a\":1}\r\ndata:line2\r\nid: 7\r\n\r\n")
        #expect(events == [ServerSentEvent(event: "vault", data: "{\"a\":1}\nline2", id: "7")])
    }

    @Test func bareCRAndDefaultEventName() {
        #expect(parse("data: x\r\rdata: y\n\n") == [ServerSentEvent(data: "x"), ServerSentEvent(data: "y")])
    }

    @Test func eventWithoutDataIsNotDispatched() {
        #expect(parse("event: vault\n\nevent: verification\ndata: {}\n\n") == [ServerSentEvent(event: "verification", data: "{}")])
    }

    @Test func leadingBOMIsSkipped() {
        #expect(parse("\u{FEFF}data: ok\n\n") == [ServerSentEvent(data: "ok")])
    }

    @Test func retryFieldIsParsed() {
        var parser = ServerSentEventParser()
        _ = parser.consume(Array("retry: 3000\n\nretry: soon\n\n".utf8))
        #expect(parser.retryMilliseconds == 3000)
    }

    @Test func eventSplitAcrossChunks() {
        var parser = ServerSentEventParser()
        #expect(parser.consume(Array("event: va".utf8)).isEmpty)
        #expect(parser.consume(Array("ult\ndata: 1\r".utf8)).isEmpty)
        #expect(parser.consume(Array("\n\r\n".utf8)) == [ServerSentEvent(event: "vault", data: "1")])
    }
}

private let pairingJSON = #"""
{"id":"p1","deviceId":"d1","deviceName":"Mac","devicePublicKey":"P","commitment":"C","approverDeviceId":null,\#
"approverPublicKey":null,"nonce":null,"grant":null,"status":"pending","expiresAt":"t"}
"""#

private let streamBody = """
retry: 1\n\n\
event: vault\ndata: {"vaultId":"v1","changeSeq":12}\n\n\
: ping\n\n\
event: membership\ndata: {"vaultId":"v1","reason":"member-added","userId":"u2"}\n\n\
event: membership\ndata: {"vaultId":"v1","reason":"something-new","userId":null}\n\n\
event: mystery\ndata: {}\n\n\
event: vault\ndata: not json\n\n\
event: invite\ndata: {"id":"i1","vaultId":"v1","status":"revealed"}\n\n\
event: verification\ndata: {"id":"x1","vaultId":"v1","status":"revealed"}\n\n\
event: verification\ndata: {"id":"x1","vaultId":"v1","status":"revealed","round":3}\n\n\
event: pairing\ndata: \(pairingJSON)\n\n
"""

private func sse(_ request: URLRequest, _ body: String, keepOpen: Bool = false) -> (HTTPURLResponse, Data) {
    var headers = ["Content-Type": "text/event-stream"]
    if keepOpen { headers[MockURLProtocol.keepOpenHeader] = "1" }
    return (httpResponse(request, headers: headers), Data(body.utf8))
}

/// Collects up to `count` events, then stops iterating (cancelling the stream).
private func collect(_ stream: AsyncStream<SyncEvent>, count: Int) async -> [SyncEvent] {
    var events: [SyncEvent] = []
    for await event in stream {
        events.append(event)
        if events.count == count { break }
    }
    return events
}

@Suite struct SyncEventsClientTests {
    @Test func mapsEventsAndReconnectsAfterTheStreamEnds() async throws {
        let server = MockServer { request in
            #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
            #expect(request.bearer == "a1")
            return sse(request, streamBody)
        }
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        let events = await collect(client.syncEvents(), count: 9)
        let pairing = try JSONDecoder().decode(APIPairingRequest.self, from: Data(pairingJSON.utf8))
        #expect(events == [
            .connected,
            .vault(vaultId: "v1", changeSeq: 12),
            .membership(vaultId: "v1", reason: .memberAdded, userId: "u2"),
            .membership(vaultId: "v1", reason: .unknown, userId: nil),
            .verification(id: "x1", vaultId: "v1", status: .revealed, round: 3),
            .pairing(pairing),
            .disconnected,
            .connected,
            .vault(vaultId: "v1", changeSeq: 12),
        ])
        #expect(server.requests(path: "events").count >= 2)
    }

    @Test func idleStreamIsDroppedAndReopened() async throws {
        let server = MockServer { request in
            sse(request, "event: vault\ndata: {\"vaultId\":\"v1\",\"changeSeq\":1}\n\n", keepOpen: true)
        }
        var timing = SyncEventsTiming.fast
        timing.idleTimeout = .milliseconds(100)
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")), timing: timing)
        let events = await collect(client.syncEvents(), count: 4)
        #expect(events == [.connected, .vault(vaultId: "v1", changeSeq: 1), .disconnected, .connected])
    }

    @Test func unauthorizedRefreshesThenReconnects() async throws {
        let server = MockServer { request in
            switch request.path {
            case "/oauth/token":
                return json(request, tokenJSON(access: "a2", refresh: "r2"))
            case "/events" where request.bearer == "a2":
                return sse(request, "event: vault\ndata: {\"vaultId\":\"v1\",\"changeSeq\":3}\n\n", keepOpen: true)
            default:
                return apiError(request, status: 401, code: "UNAUTHORIZED")
            }
        }
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        let events = await collect(client.syncEvents(), count: 2)
        #expect(events == [.connected, .vault(vaultId: "v1", changeSeq: 3)])
        #expect(server.oauthRequests("token").count == 1)
    }

    @Test func finishesWhenRefreshIsRejected() async throws {
        let signedOut = Counter()
        let store = InMemoryTokenStore(tokens("a1", "r1"))
        let server = MockServer { request in
            request.path == "/oauth/token"
                ? apiError(request, status: 400, code: "INVALID_GRANT")
                : apiError(request, status: 401, code: "UNAUTHORIZED")
        }
        let client = server.client(store: store) { signedOut.increment() }
        let events = await collect(client.syncEvents(), count: 100)
        #expect(events.isEmpty)
        #expect(try store.load() == nil)
        #expect(signedOut.count == 1)
    }

    @Test func finishesWhenSignedOutOrUnconfigured() async {
        let server = MockServer { request in sse(request, "") }
        #expect(await collect(server.client(store: InMemoryTokenStore()).syncEvents(), count: 10).isEmpty)
        let unconfigured = APIClient(configuration: APIConfiguration(origin: nil), tokenStore: InMemoryTokenStore(tokens("a", "r")))
        #expect(await collect(unconfigured.syncEvents(), count: 10).isEmpty)
        #expect(server.requests.isEmpty)
    }

    @Test func failedConnectionsBackOffAndRetry() async throws {
        let attempts = Counter()
        let server = MockServer { request in
            if attempts.increment() < 3 { throw URLError(.cannotConnectToHost) }
            return sse(request, "event: vault\ndata: {\"vaultId\":\"v1\",\"changeSeq\":9}\n\n", keepOpen: true)
        }
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        let events = await collect(client.syncEvents(), count: 2)
        #expect(events == [.connected, .vault(vaultId: "v1", changeSeq: 9)])
        #expect(attempts.count == 3)
    }

    /// The server may close a stream at once (e.g. more than 10 open for this member): reconnects
    /// keep backing off instead of retrying every `initialBackoff`.
    @Test func streamsClosedAtOnceKeepBackingOff() async throws {
        let opened = Mutex<[ContinuousClock.Instant]>([])
        let server = MockServer { request in
            opened.withLock { $0.append(.now) }
            return sse(request, "")
        }
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        let events = await collect(client.syncEvents(), count: 10) // 5 × connected/disconnected
        #expect(events.count == 10)
        let times = opened.withLock { $0 }
        try #require(times.count >= 5)
        // .fast: 10 ms doubling to 40 ms. Without backoff every gap would stay near 10 ms.
        #expect(times[4] - times[3] >= .milliseconds(35))
        #expect(times[4] - times[0] >= .milliseconds(100))
    }

    @Test func refusedStreamHonoursRetryAfter() async throws {
        let opened = Mutex<[ContinuousClock.Instant]>([])
        let server = MockServer { request in
            let count = opened.withLock { $0.append(.now); return $0.count }
            if count == 1 { return apiError(request, status: 429, code: "RATE_LIMITED", headers: ["Retry-After": "1"]) }
            return sse(request, "event: vault\ndata: {\"vaultId\":\"v1\",\"changeSeq\":4}\n\n", keepOpen: true)
        }
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        let events = await collect(client.syncEvents(), count: 2)
        #expect(events == [.connected, .vault(vaultId: "v1", changeSeq: 4)])
        let times = opened.withLock { $0 }
        try #require(times.count == 2)
        #expect(times[1] - times[0] >= .milliseconds(950))
    }
}
