@testable import APIKit
import Foundation
import Testing

private let grant = APIVaultGrant(userId: "u1", keyVersion: 1, granterId: "u1", ephemeralPublicKey: "E", wrap: "W")
private let memberJSON = #"""
{"userId":"u1","name":"A","email":"a@b.c","role":"owner","state":"active","sources":[],"identityPublicKey":null,\#
"joinedAt":"t","grantedAt":null,"grant":null,"pin":null}
"""#
private let vaultJSON = #"""
{"id":"v1","name":"P","kind":"personal","ownerId":"u1","keyVersion":1,"changeSeq":0,"rotationPending":false,
"memberCount":1,"pendingCount":0,"createdAt":"t","updatedAt":"t","me":\#(memberJSON)}
"""#
private let envelopeJSON = #"{"id":"i1","vaultId":"v1","rev":2,"seq":5,"keyVersion":1,"blob":null,"deleted":true,"updatedAt":"t"}"#

private let deviceJSON = #"""
{"id":"d1","name":"Mac Studio","platform":"macos","appVersion":"1.2.3","lastSeenAt":"t","createdAt":"t",\#
"current":true,"hasGrant":false,"signedIn":true}
"""#

@Suite struct RequestTests {
    private func server() -> MockServer {
        MockServer { request in
            switch (request.httpMethod ?? "", request.path) {
            case ("POST", "/vaults"), ("GET", "/vaults/v1"):
                return json(request, vaultJSON)
            case ("GET", "/vaults"):
                return json(request, #"{"items":[\#(vaultJSON)]}"#)
            case ("DELETE", "/vaults/v1"):
                return (httpResponse(request, status: 204), Data())
            case ("GET", "/keys/pairing"):
                return json(request, #"{"items":[]}"#)
            case ("GET", "/vaults/v1/changes"):
                return json(request, #"{"items":[\#(envelopeJSON)],"cursor":5,"hasMore":false}"#)
            case ("DELETE", "/vaults/v1/items/i1"):
                return json(request, envelopeJSON)
            case ("POST", "/vaults/v1/items/batch"):
                return json(request, #"{"changeSeq":6,"items":[\#(envelopeJSON)]}"#)
            case ("POST", "/devices/sign-out-others"):
                return json(request, #"{"revoked":3}"#)
            case ("GET", "/session"):
                return json(request, sessionInfoJSON)
            case ("POST", "/devices"):
                return json(request, status: 201, deviceJSON)
            case ("GET", "/devices"):
                return json(request, #"{"items":[\#(deviceJSON)]}"#)
            case ("DELETE", "/devices/d1"):
                return (httpResponse(request, status: 204), Data())
            default:
                // Copera has no 404: missing resources are `400 NOT_FOUND`.
                return apiError(request, status: 400, code: "NOT_FOUND")
            }
        }
    }

    @Test func sessionAndDeviceRoutes() async throws {
        let server = server()
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        let session = try await client.currentSession()
        #expect(session.userId == "0123456789abcdef01234567" && session.workspaceName == "Acme" && session.deviceId == nil)
        let device = try await client.bindDevice(APIBindDeviceRequest(name: "Mac Studio", appVersion: "1.2.3", deviceId: "d0"))
        #expect(device.id == "d1")
        let bind = try #require(server.requests(path: "devices").first { $0.httpMethod == "POST" })
        #expect(bind.jsonBody["name"] as? String == "Mac Studio")
        #expect(bind.jsonBody["platform"] as? String == "macos")
        #expect(bind.jsonBody["appVersion"] as? String == "1.2.3")
        #expect(bind.jsonBody["deviceId"] as? String == "d0")
        #expect(try await client.devices().map(\.id) == ["d1"])
        try await client.deleteDevice(id: "d1")
        #expect(server.requests.allSatisfy { $0.url?.path().hasPrefix("/public/v1/ssh/") == true })
        #expect(server.requests.allSatisfy { $0.bearer == "a1" })
    }

    @Test func bindDeviceOmitsAbsentHint() async throws {
        let server = server()
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        _ = try await client.bindDevice(APIBindDeviceRequest(name: "Mac"))
        let body = try #require(server.requests.first).jsonBody
        #expect(body["deviceId"] == nil && body["appVersion"] == nil)
    }

    @Test func keyProofOnlyOnStarRoutes() async throws {
        let server = server()
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        let proof = Data([0xFB, 0xFF, 0xFE, 0x01])
        _ = try await client.createVault(APICreateVaultRequest(id: "v1", name: "P", kind: .personal, grant: grant), proof: proof)
        try await client.deleteVault(id: "v1", proof: proof)
        _ = try await client.vaults()
        _ = try await client.vault(id: "v1")

        let requests = server.requests
        #expect(requests.count == 4)
        #expect(requests.allSatisfy { $0.bearer == "a1" })
        let proofs = requests.map { $0.value(forHTTPHeaderField: "X-Key-Proof") }
        #expect(proofs == ["-__-AQ", "-__-AQ", nil, nil])
        let created = requests[0].jsonBody
        #expect(created["kind"] as? String == "personal")
        #expect((created["grant"] as? [String: Any])?["keyVersion"] as? Int == 1)
    }

    @Test func listShapes() async throws {
        let server = server()
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        #expect(try await client.vaults().map(\.id) == ["v1"])
        #expect(try await client.openPairings().isEmpty)
        try await client.signOutOtherDevices()
        #expect(server.requests(path: "devices/sign-out-others").count == 1)
    }

    @Test func keyBundleNotFoundIsNil() async throws {
        let server = server()
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        #expect(try await client.keyBundle() == nil)
    }

    @Test func changesSendsCursorAndLimit() async throws {
        let server = server()
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        let page = try await client.changes(vaultId: "v1", cursor: 42, limit: 100)
        #expect(page.cursor == 5)
        #expect(page.items.first?.blob == nil)
        _ = try await client.changes(vaultId: "v1", cursor: 0, limit: nil)
        let queries = server.requests.map { URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [] }
        #expect(queries[0] == [URLQueryItem(name: "cursor", value: "42"), URLQueryItem(name: "limit", value: "100")])
        #expect(queries[1] == [URLQueryItem(name: "cursor", value: "0")])
        #expect(server.requests[0].url?.absoluteString.hasPrefix(server.origin.absoluteString + "/public/v1/ssh/vaults/v1/changes") == true)
    }

    @Test func itemBodies() async throws {
        let server = server()
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        _ = try await client.deleteItem(vaultId: "v1", itemId: "i1", baseRev: 2)
        let ops = [APIBatchOp(id: "i1", baseRev: 2, blob: nil, deleted: true), APIBatchOp(id: "i2", baseRev: 0, blob: "B", deleted: false)]
        let response = try await client.batch(vaultId: "v1", APIBatchRequest(keyVersion: 1, ops: ops))
        #expect(response.changeSeq == 6)

        #expect(server.requests[0].jsonBody["baseRev"] as? Int == 2)
        let sentOps = try #require(server.requests[1].jsonBody["ops"] as? [[String: Any]])
        #expect(sentOps[0]["blob"] is NSNull) // explicit null, not omitted
        #expect(sentOps[1]["blob"] as? String == "B")
    }

    @Test func errorBodiesDecode() async throws {
        let server = MockServer { request in
            switch request.path {
            case "/vaults/v1/items/i1":
                return apiError(request, status: 409, code: "VERSION_CONFLICT", extra: #","rev":4"#)
            case "/vaults/v1/items/batch":
                return apiError(request, status: 409, code: "VERSION_CONFLICT", extra: #","conflicts":[{"id":"i1","rev":3}]"#)
            case "/vaults/v1/rotate":
                return apiError(request, status: 409, code: "KEY_VERSION_MISMATCH", extra: #","keyVersion":7"#)
            case "/session":
                return apiError(request, status: 418, code: "BRAND_NEW_CODE")
            default:
                return (httpResponse(request, status: 502), Data("<html>".utf8))
            }
        }
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))

        let single = await #expect(throws: APIError.self) {
            try await client.putItem(vaultId: "v1", itemId: "i1", APIPutItemRequest(baseRev: 1, keyVersion: 1, blob: "B"))
        }
        #expect(single == APIError(status: 409, code: .versionConflict, message: "m", rev: 4))

        let batch = await #expect(throws: APIError.self) {
            try await client.batch(vaultId: "v1", APIBatchRequest(keyVersion: 1, ops: []))
        }
        #expect(batch?.conflicts == [APIRevConflict(id: "i1", rev: 3)])

        let rotate = await #expect(throws: APIError.self) {
            try await client.rotateVault(
                vaultId: "v1",
                APIRotateVaultRequest(fromKeyVersion: 1, keyVersion: 2, grants: [], items: []),
                proof: Data([1])
            )
        }
        #expect(rotate?.keyVersion == 7)
        #expect(rotate?.code == .keyVersionMismatch)

        let unknown = await #expect(throws: APIError.self) { try await client.currentSession() }
        #expect(unknown?.code == .unknown)
        #expect(unknown?.status == 418)

        let html = await #expect(throws: APIError.self) { try await client.devices() }
        #expect(html?.status == 502)
        #expect(html?.code == .unknown)
    }

    @Test func retryAfterSecondsAndHTTPDate() async throws {
        let server = MockServer { request in
            if request.path == "/session" {
                return apiError(request, status: 429, code: "RATE_LIMITED", headers: ["Retry-After": "7"])
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "GMT")
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
            let date = formatter.string(from: Date().addingTimeInterval(120))
            return apiError(request, status: 503, code: "WRITE_CONFLICT", headers: ["Retry-After": date])
        }
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))

        let limited = await #expect(throws: APIError.self) { try await client.currentSession() }
        #expect(limited?.code == .rateLimited)
        #expect(limited?.retryAfter == 7)

        let busy = await #expect(throws: APIError.self) { try await client.vaults() }
        #expect(busy?.code == .writeConflict)
        let seconds = try #require(busy?.retryAfter)
        #expect(seconds > 110 && seconds <= 120)
    }

    @Test func retryAfterParser() {
        let now = Date(timeIntervalSince1970: 784_111_777 - 60) // Sun, 06 Nov 1994 08:49:37 GMT minus 1 min
        #expect(RetryAfter.parse("Sun, 06 Nov 1994 08:49:37 GMT", now: now) == 60)
        #expect(RetryAfter.parse(" 120 ") == 120)
        #expect(RetryAfter.parse("-5") == 0)
        #expect(RetryAfter.parse("soon") == nil)
    }
}
