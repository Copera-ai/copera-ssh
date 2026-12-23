@testable import APIKit
import Foundation
import Synchronization

/// Routes requests to per-host handlers so parallel tests never share state.
/// Use ``MockServer`` to get a unique host and a configured `URLSession`.
final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) async throws -> (HTTPURLResponse, Data)

    private static let handlers = Mutex<[String: Handler]>([:])

    /// A response carrying this header stays open after its body until the
    /// client cancels it (a silent stream).
    static let keepOpenHeader = "X-Mock-Keep-Open"

    static func register(host: String, handler: @escaping Handler) {
        handlers.withLock { $0[host] = handler }
    }

    static func unregister(host: String) {
        handlers.withLock { $0[host] = nil }
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private let loader = Mutex<Task<Void, Never>?>(nil)

    override func startLoading() {
        let request = Self.withBody(request)
        let handler = request.url?.host().flatMap { host in Self.handlers.withLock { $0[host] } }
        let client = client
        let protocolRef = UncheckedBox(self)
        let task = Task {
            guard let handler else {
                client?.urlProtocol(protocolRef.value, didFailWithError: URLError(.cannotConnectToHost))
                return
            }
            do {
                let (response, data) = try await handler(request)
                if (300..<400).contains(response.statusCode), let target = response.value(forHTTPHeaderField: "Location"),
                   let url = URL(string: target) {
                    // Asks the session's delegate, as HTTP does. When it refuses, the 3xx is the answer.
                    var next = request
                    next.url = url
                    client?.urlProtocol(protocolRef.value, wasRedirectedTo: next, redirectResponse: response)
                }
                client?.urlProtocol(protocolRef.value, didReceive: response, cacheStoragePolicy: .notAllowed)
                if !data.isEmpty { client?.urlProtocol(protocolRef.value, didLoad: data) }
                if response.value(forHTTPHeaderField: Self.keepOpenHeader) != nil { return }
                client?.urlProtocolDidFinishLoading(protocolRef.value)
            } catch {
                client?.urlProtocol(protocolRef.value, didFailWithError: error)
            }
        }
        loader.withLock { $0 = task }
    }

    override func stopLoading() {
        loader.withLock { $0?.cancel() }
    }

    /// URLSession moves bodies into `httpBodyStream`; read it back for handlers.
    private static func withBody(_ request: URLRequest) -> URLRequest {
        guard request.httpBody == nil, let stream = request.httpBodyStream else { return request }
        var request = request
        var data = Data()
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        request.httpBody = data
        return request
    }
}

struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// A fake API scoped to one test: unique host, a URLSession routed to
/// ``MockURLProtocol`` and a request log.
final class MockServer: Sendable {
    let host: String
    let session: URLSession
    private let log = RequestLog()

    /// The Copera origin of this server; sync routes are under ``apiPrefix``.
    var origin: URL { URL(string: "https://\(host)")! }
    static let apiPrefix = "/public/v1/ssh"

    init(handler: @escaping MockURLProtocol.Handler) {
        host = "test-\(UUID().uuidString.lowercased()).example"
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        session = URLSession(configuration: config)
        MockURLProtocol.register(host: host) { [log] request in
            log.append(request)
            return try await handler(request)
        }
    }

    deinit {
        MockURLProtocol.unregister(host: host)
    }

    var requests: [URLRequest] { log.all }

    func requests(path: String) -> [URLRequest] {
        requests.filter { $0.url?.path() == "\(Self.apiPrefix)/\(path)" }
    }

    /// Requests to `<origin>/oauth/<path>`.
    func oauthRequests(_ path: String) -> [URLRequest] {
        requests.filter { $0.url?.path() == "/oauth/\(path)" }
    }

    /// A client against this server with fast test timings and an injectable clock.
    func client(
        store: any TokenStore,
        timing: SyncEventsTiming = .fast,
        onSignedOut: (@Sendable () -> Void)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) -> APIClient {
        APIClient(
            configuration: APIConfiguration(origin: origin),
            tokenStore: store,
            session: session,
            onSignedOut: onSignedOut,
            timing: timing,
            now: now
        )
    }
}

extension SyncEventsTiming {
    static let fast = SyncEventsTiming(
        initialBackoff: .milliseconds(10),
        maxBackoff: .milliseconds(40),
        jitter: 0,
        idleTimeout: .seconds(10),
        watchdogInterval: .milliseconds(20)
    )
}

final class RequestLog: Sendable {
    private let requests = Mutex<[URLRequest]>([])
    func append(_ request: URLRequest) { requests.withLock { $0.append(request) } }
    var all: [URLRequest] { requests.withLock { $0 } }
}

/// Thread-safe counter for handler calls.
final class Counter: Sendable {
    private let value = Mutex(0)
    @discardableResult func increment() -> Int { value.withLock { $0 += 1; return $0 } }
    var count: Int { value.withLock { $0 } }
}

// MARK: - Request / response helpers

extension URLRequest {
    /// The path relative to the sync API prefix (`/vaults`), or the full path for `/oauth/*`.
    var path: String {
        let full = url?.path() ?? ""
        return full.hasPrefix(MockServer.apiPrefix) ? String(full.dropFirst(MockServer.apiPrefix.count)) : full
    }
    var bearer: String? {
        value(forHTTPHeaderField: "Authorization").map { String($0.dropFirst("Bearer ".count)) }
    }

    /// `application/x-www-form-urlencoded` body as a dictionary (last value wins).
    var formBody: [String: String] {
        guard let httpBody, let text = String(data: httpBody, encoding: .utf8) else { return [:] }
        var fields: [String: String] = [:]
        for pair in text.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? "" }
            fields[parts[0]] = parts.count > 1 ? parts[1] : ""
        }
        return fields
    }

    var jsonBody: [String: Any] {
        guard let httpBody, let object = try? JSONSerialization.jsonObject(with: httpBody) as? [String: Any] else { return [:] }
        return object
    }
}

func httpResponse(_ request: URLRequest, status: Int = 200, headers: [String: String] = [:]) -> HTTPURLResponse {
    HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
}

func json(_ request: URLRequest, status: Int = 200, headers: [String: String] = [:], _ body: String) -> (HTTPURLResponse, Data) {
    (httpResponse(request, status: status, headers: headers.merging(["Content-Type": "application/json"]) { $1 }), Data(body.utf8))
}

func apiError(_ request: URLRequest, status: Int, code: String, extra: String = "", headers: [String: String] = [:]) -> (HTTPURLResponse, Data) {
    json(request, status: status, headers: headers, #"{"statusCode":\#(status),"error":"E","message":"m","code":"\#(code)"\#(extra)}"#)
}

let sessionInfoJSON = #"""
{"userId":"0123456789abcdef01234567","workspaceId":"aaaaaaaaaaaaaaaaaaaaaaaa","workspaceName":"Acme",\#
"name":"A","email":"a@b.c","hasKeys":false,"deviceId":null}
"""#

/// A Copera token response.
func tokenJSON(access: String, refresh: String, expiresIn: Int = 3600) -> String {
    #"{"access_token":"\#(access)","refresh_token":"\#(refresh)","expires_in":\#(expiresIn),"token_type":"Bearer","scope":"access_ssh"}"#
}

/// Tokens valid for an hour from now.
func tokens(_ access: String, _ refresh: String, expiresAt: Date = Date().addingTimeInterval(3600)) -> AuthTokens {
    AuthTokens(accessToken: access, refreshToken: refresh, expiresAt: expiresAt)
}
