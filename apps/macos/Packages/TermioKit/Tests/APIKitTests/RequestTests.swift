@testable import APIKit
import Foundation
import Testing

private let grant = APIVaultGrant(userId: "u1", keyVersion: 1, granterId: "u1", ephemeralPublicKey: "E", wrap: "W")
private let memberJSON = #"{"userId":"u1","email":"a@b.c","name":"A","role":"owner","identityPublicKey":null,"joinedAt":"t"}"#
private let vaultJSON = #"""
{"id":"v1","name":"P","kind":"personal","ownerId":"u1","keyVersion":1,"changeSeq":0,"rotationPending":false,
"memberCount":1,"createdAt":"t","updatedAt":"t","me":\#(memberJSON)}
"""#
private let envelopeJSON = #"{"id":"i1","vaultId":"v1","rev":2,"seq":5,"keyVersion":1,"blob":null,"deleted":true,"updatedAt":"t"}"#

@Suite struct RequestTests {
    private func server() -> MockServer {
        MockServer { request in
            switch (request.httpMethod ?? "", request.path) {
            case ("POST", "/api/vaults"), ("GET", "/api/vaults/v1"):
                return json(request, vaultJSON)
            case ("GET", "/api/vaults"):
                return json(request, "[\(vaultJSON)]")
            case ("DELETE", "/api/vaults/v1"):
                return (httpResponse(request, status: 204), Data())
            case ("GET", "/api/keys/pairing"):
                return json(request, #"{"items":[]}"#)
            case ("GET", "/api/vaults/v1/changes"):
                return json(request, #"{"items":[\#(envelopeJSON)],"cursor":5,"hasMore":false}"#)
            case ("DELETE", "/api/vaults/v1/items/i1"):
                return json(request, envelopeJSON)
            case ("POST", "/api/vaults/v1/items/batch"):
                return json(request, #"{"changeSeq":6,"items":[\#(envelopeJSON)]}"#)
            case ("POST", "/api/devices/sign-out-all"):
                return json(request, #"{"revoked":3}"#)
            case ("PATCH", "/api/vaults/v1/members/u2"):
                return json(request, memberJSON)
            default:
                return apiError(request, status: 404, code: "NOT_FOUND")
            }
        }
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
        #expect(try await client.signOutAllDevices() == 3)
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
        #expect(server.requests[0].url?.absoluteString.hasPrefix(server.baseURL.absoluteString + "/vaults/v1/changes") == true)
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

    @Test func setRoleSendsRawRole() async throws {
        let server = server()
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        _ = try await client.setRole(vaultId: "v1", userId: "u2", role: .viewer)
        #expect(server.requests[0].jsonBody["role"] as? String == "viewer")
    }

    @Test func errorBodiesDecode() async throws {
        let server = MockServer { request in
            switch request.path {
            case "/api/vaults/v1/items/i1":
                return apiError(request, status: 409, code: "VERSION_CONFLICT", extra: #","rev":4"#)
            case "/api/vaults/v1/items/batch":
                return apiError(request, status: 409, code: "VERSION_CONFLICT", extra: #","conflicts":[{"id":"i1","rev":3}]"#)
            case "/api/vaults/v1/rotate":
                return apiError(request, status: 409, code: "KEY_VERSION_MISMATCH", extra: #","keyVersion":7"#)
            case "/api/me":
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
                APIRotateVaultRequest(fromKeyVersion: 1, keyVersion: 2, removeUserIds: [], grants: [], items: []),
                proof: Data([1])
            )
        }
        #expect(rotate?.keyVersion == 7)
        #expect(rotate?.code == .keyVersionMismatch)

        let unknown = await #expect(throws: APIError.self) { try await client.me() }
        #expect(unknown?.code == .unknown)
        #expect(unknown?.status == 418)

        let html = await #expect(throws: APIError.self) { try await client.devices() }
        #expect(html?.status == 502)
        #expect(html?.code == .unknown)
    }

    @Test func retryAfterSecondsAndHTTPDate() async throws {
        let server = MockServer { request in
            if request.path == "/api/me" {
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

        let limited = await #expect(throws: APIError.self) { try await client.me() }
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
