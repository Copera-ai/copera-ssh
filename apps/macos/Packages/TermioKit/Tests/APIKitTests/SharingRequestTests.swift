@testable import APIKit
import Foundation
import Testing

// Every sharing route of `docs/api-sharing.md` / `docs/api.md` against the contract.

private let proof = Data([0xFB, 0xFF, 0xFE, 0x01])
private let proofHeader = "-__-AQ"
private let grant = APIVaultGrant(userId: "u2", keyVersion: 3, granterId: "u1", ephemeralPublicKey: "E", wrap: "W")

/// Fixed answers by `"METHOD path"`: status and contract-shaped body.
private let sharingRoutes: [String: (Int, String)] = [
    "GET /vaults": (200, #"{"items":[\#(sampleVaultJSON)]}"#),
    "POST /vaults": (201, sampleVaultJSON),
    "GET /vaults/v1": (200, sampleVaultJSON),
    "PATCH /vaults/v1": (200, sampleVaultJSON),
    "POST /vaults/v1/owner": (200, sampleVaultJSON),
    "POST /vaults/v1/rotate": (200, #"{"keyVersion":4,"changeSeq":43}"#),
    "GET /vaults/v1/access": (200, #"{"items":[\#(sampleAccessUserJSON),\#(sampleAccessTeamJSON)]}"#),
    "PUT /vaults/v1/access": (201, sampleAccessTeamJSON),
    "PATCH /vaults/v1/access/team/t1": (200, sampleAccessTeamJSON),
    "GET /vaults/v1/members": (200, #"{"items":[\#(sampleOwnMemberJSON),\#(samplePendingMemberJSON)]}"#),
    "POST /vaults/v1/members/u2/grant": (200, samplePendingMemberJSON),
    "PUT /vaults/v1/pins/u2": (200, samplePinJSON),
    "GET /directory/members": (200, #"{"items":[{"userId":"u2","name":"Bob","email":"bob@example.com","hasKeys":false}],"nextCursor":"c2"}"#),
    "GET /directory/teams": (200, #"{"items":[{"teamId":"t1","name":"Ops","memberCount":12}],"nextCursor":null}"#),
    "POST /vaults/v1/verifications": (201, sampleVerificationJSON),
    "GET /verifications": (200, #"{"incoming":[\#(sampleVerificationJSON)],"outgoing":[\#(sampleRevealedVerificationJSON)]}"#),
]

/// Answers every sharing route with a contract-shaped body.
private func sharingServer() -> MockServer {
    MockServer { request in
        let route = "\(request.httpMethod ?? "") \(request.path)"
        if let (status, body) = sharingRoutes[route] { return json(request, status: status, body) }
        if route.hasPrefix("GET /verifications/") || route.hasPrefix("POST /verifications/") {
            return json(request, sampleRevealedVerificationJSON)
        }
        if route.hasPrefix("DELETE ") { return (httpResponse(request, status: 204), Data()) }
        return apiError(request, status: 400, code: "NOT_FOUND")
    }
}

/// One expected request: method, path under the API prefix, ✱ or not, exact body keys (`nil` = no body).
private struct Expected: Sendable {
    var method: String
    var path: String
    var proof: Bool
    var body: Set<String>?
}

private typealias Call = (APIClient) async throws -> Void

private func check(_ cases: [(Call, Expected)]) async throws {
    let server = sharingServer()
    let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
    for (call, _) in cases { try await call(client) }
    let requests = server.requests
    try #require(requests.count == cases.count)
    for (request, (_, want)) in zip(requests, cases) {
        let label = "\(want.method) \(want.path)"
        #expect(request.httpMethod == want.method, "\(label)")
        #expect(request.url?.path() == "/public/v1/ssh/\(want.path)", "\(label)")
        #expect(request.bearer == "a1", "\(label)")
        #expect(request.value(forHTTPHeaderField: "X-Key-Proof") == (want.proof ? proofHeader : nil), "\(label)")
        if let keys = want.body {
            #expect(Set(request.jsonBody.keys) == keys, "\(label)")
        } else {
            #expect(request.httpBody?.isEmpty ?? true, "\(label)")
        }
    }
}

@Suite struct SharingRequestTests {
    @Test func vaultRoutes() async throws {
        let rotate = APIRotateVaultRequest(fromKeyVersion: 3, keyVersion: 4, grants: [grant], pendingUserIds: ["u3"], items: [])
        try await check([
            (
                { let value = try await $0.vaults().map(\.id); #expect(value == ["v1"]) },
                Expected(method: "GET", path: "vaults", proof: false)
            ),
            ({ _ = try await $0.vault(id: "v1") }, Expected(method: "GET", path: "vaults/v1", proof: false)),
            (
                { _ = try await $0.createVault(APICreateVaultRequest(id: "v1", name: "T", kind: .shared, grant: grant), proof: proof) },
                Expected(method: "POST", path: "vaults", proof: true, body: ["id", "name", "kind", "grant"])
            ),
            (
                { _ = try await $0.renameVault(id: "v1", name: "N") },
                Expected(method: "PATCH", path: "vaults/v1", proof: false, body: ["name"])
            ),
            ({ try await $0.deleteVault(id: "v1", proof: proof) }, Expected(method: "DELETE", path: "vaults/v1", proof: true)),
            (
                {
                    let value = try await $0.rotateVault(vaultId: "v1", rotate, proof: proof)
                    #expect(value == APIRotateVaultResponse(keyVersion: 4, changeSeq: 43))
                },
                Expected(
                    method: "POST", path: "vaults/v1/rotate", proof: true,
                    body: ["fromKeyVersion", "keyVersion", "grants", "pendingUserIds", "items"]
                )
            ),
            (
                { _ = try await $0.transferOwnership(vaultId: "v1", to: "u2", proof: proof) },
                Expected(method: "POST", path: "vaults/v1/owner", proof: true, body: ["userId"])
            ),
        ])
    }

    @Test func accessRoutes() async throws {
        try await check([
            (
                { let value = try await $0.access(vaultId: "v1").map(\.principalId); #expect(value == ["u2", "t1"]) },
                Expected(method: "GET", path: "vaults/v1/access", proof: false)
            ),
            (
                { _ = try await $0.putAccess(vaultId: "v1", APIPutAccessRequest(principalType: .team, principalId: "t1", role: .editor), proof: proof) },
                Expected(method: "PUT", path: "vaults/v1/access", proof: true, body: ["principalType", "principalId", "role"])
            ),
            (
                { _ = try await $0.updateAccess(vaultId: "v1", principalType: .team, principalId: "t1", role: .manager, proof: proof) },
                Expected(method: "PATCH", path: "vaults/v1/access/team/t1", proof: true, body: ["role"])
            ),
            // Removing only takes access away: not ✱.
            (
                { try await $0.deleteAccess(vaultId: "v1", principalType: .user, principalId: "u2") },
                Expected(method: "DELETE", path: "vaults/v1/access/user/u2", proof: false)
            ),
        ])
    }

    @Test func memberGrantPinAndLeaveRoutes() async throws {
        try await check([
            (
                { let value = try await $0.members(vaultId: "v1").map(\.userId); #expect(value == ["u1", "u2"]) },
                Expected(method: "GET", path: "vaults/v1/members", proof: false)
            ),
            (
                { _ = try await $0.grantMember(vaultId: "v1", userId: "u2", grant: grant, proof: proof) },
                Expected(method: "POST", path: "vaults/v1/members/u2/grant", proof: true, body: ["grant"])
            ),
            (
                {
                    let value = try await $0.putPin(vaultId: "v1", subjectId: "u2", kind: .verified, pin: "PIN", proof: proof)
                    #expect(value.kind == .verified)
                },
                Expected(method: "PUT", path: "vaults/v1/pins/u2", proof: true, body: ["kind", "pin"])
            ),
            ({ try await $0.leaveVault(vaultId: "v1") }, Expected(method: "DELETE", path: "vaults/v1/members/me", proof: false)),
        ])
    }

    @Test func verificationRoutes() async throws {
        try await check([
            (
                { let value = try await $0.createVerification(vaultId: "v1", userId: "u2").status; #expect(value == .pending) },
                Expected(method: "POST", path: "vaults/v1/verifications", proof: false, body: ["userId"])
            ),
            (
                { let value = try await $0.verifications().outgoing.map(\.id); #expect(value == ["x2"]) },
                Expected(method: "GET", path: "verifications", proof: false)
            ),
            ({ _ = try await $0.verification(id: "x1") }, Expected(method: "GET", path: "verifications/x1", proof: false)),
            (
                { _ = try await $0.acceptVerification(id: "x1", commitment: "C") },
                Expected(method: "POST", path: "verifications/x1/accept", proof: false, body: ["commitment"])
            ),
            (
                { _ = try await $0.respondVerification(id: "x1", round: 2, nonce: "N") },
                Expected(method: "POST", path: "verifications/x1/respond", proof: false, body: ["round", "nonce"])
            ),
            (
                { _ = try await $0.revealVerification(id: "x1", round: 2, nonce: "N") },
                Expected(method: "POST", path: "verifications/x1/reveal", proof: false, body: ["round", "nonce"])
            ),
            (
                { _ = try await $0.confirmVerification(id: "x1", round: 2, pin: "PIN", proof: proof) },
                Expected(method: "POST", path: "verifications/x1/confirm", proof: true, body: ["round", "pin"])
            ),
            ({ _ = try await $0.restartVerification(id: "x1") }, Expected(method: "POST", path: "verifications/x1/restart", proof: false)),
            ({ _ = try await $0.declineVerification(id: "x1") }, Expected(method: "POST", path: "verifications/x1/decline", proof: false)),
            ({ _ = try await $0.cancelVerification(id: "x1") }, Expected(method: "POST", path: "verifications/x1/cancel", proof: false)),
        ])
    }

    @Test func bodyValues() async throws {
        let server = sharingServer()
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        _ = try await client.rotateVault(
            vaultId: "v1",
            APIRotateVaultRequest(
                fromKeyVersion: 3, keyVersion: 4, grants: [grant], pendingUserIds: ["u3"],
                items: [APIRotateItem(id: "i1", baseRev: 7, blob: "B")]
            ),
            proof: proof
        )
        _ = try await client.putAccess(vaultId: "v1", APIPutAccessRequest(principalType: .user, principalId: "u2", role: .viewer), proof: proof)
        _ = try await client.updateAccess(vaultId: "v1", principalType: .team, principalId: "t1", role: .manager, proof: proof)
        _ = try await client.grantMember(vaultId: "v1", userId: "u2", grant: grant, proof: proof)
        _ = try await client.putPin(vaultId: "v1", subjectId: "u2", kind: .tofu, pin: "PIN", proof: proof)
        _ = try await client.respondVerification(id: "x1", round: 2, nonce: "N")
        _ = try await client.confirmVerification(id: "x1", round: 3, pin: "P94", proof: proof)
        _ = try await client.transferOwnership(vaultId: "v1", to: "u2", proof: proof)
        let bodies = server.requests.map(\.jsonBody)

        #expect(bodies[0]["fromKeyVersion"] as? Int == 3 && bodies[0]["keyVersion"] as? Int == 4)
        #expect(bodies[0]["pendingUserIds"] as? [String] == ["u3"] && bodies[0]["removeUserIds"] == nil)
        #expect((bodies[0]["grants"] as? [[String: Any]])?.first?["userId"] as? String == "u2")
        #expect((bodies[0]["items"] as? [[String: Any]])?.first?["baseRev"] as? Int == 7)
        #expect(bodies[1]["principalType"] as? String == "user" && bodies[1]["principalId"] as? String == "u2")
        #expect(bodies[1]["role"] as? String == "viewer")
        #expect(bodies[2]["role"] as? String == "manager")
        let sentGrant = try #require(bodies[3]["grant"] as? [String: Any])
        #expect(Set(sentGrant.keys) == ["userId", "keyVersion", "granterId", "ephemeralPublicKey", "wrap"])
        #expect(sentGrant["keyVersion"] as? Int == 3)
        #expect(bodies[4]["kind"] as? String == "tofu" && bodies[4]["pin"] as? String == "PIN")
        #expect(bodies[5]["round"] as? Int == 2 && bodies[5]["nonce"] as? String == "N")
        #expect(bodies[6]["round"] as? Int == 3 && bodies[6]["pin"] as? String == "P94")
        #expect(bodies[7]["userId"] as? String == "u2")
    }

    @Test func directoryQueryAndPaging() async throws {
        let server = sharingServer()
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))
        let members = try await client.directoryMembers(query: "bo", cursor: "c1", limit: 20)
        #expect(members.nextCursor == "c2" && members.items.map(\.userId) == ["u2"] && members.items.first?.hasKeys == false)
        let teams = try await client.directoryTeams(query: nil, cursor: nil, limit: nil)
        #expect(teams.nextCursor == nil && teams.items.first?.memberCount == 12)
        _ = try await client.directoryMembers(query: "", cursor: nil, limit: 5)

        let requests = server.requests
        #expect(requests.map { $0.url?.path() } == [
            "/public/v1/ssh/directory/members", "/public/v1/ssh/directory/teams", "/public/v1/ssh/directory/members",
        ])
        #expect(requests.allSatisfy { $0.httpMethod == "GET" && $0.value(forHTTPHeaderField: "X-Key-Proof") == nil })
        let queries = requests.map { URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [] }
        #expect(queries[0] == [
            URLQueryItem(name: "query", value: "bo"), URLQueryItem(name: "cursor", value: "c1"), URLQueryItem(name: "limit", value: "20"),
        ])
        #expect(queries[1].isEmpty)
        #expect(queries[2] == [URLQueryItem(name: "limit", value: "5")])
    }

    @Test func errorEnvelopeExtras() async throws {
        let server = MockServer { request in
            switch "\(request.httpMethod ?? "") \(request.path)" {
            case "DELETE /vaults/v1/members/me":
                apiError(request, status: 409, code: "TEAM_MEMBER", extra: #","teamIds":["t1","t2"]"#)
            case "POST /vaults/v1/verifications":
                apiError(request, status: 409, code: "VERIFICATION_OPEN", extra: #","verificationId":"x9""#)
            case "PUT /vaults/v1/access":
                apiError(request, status: 413, code: "LIMIT_EXCEEDED", extra: #","limit":"access""#)
            default:
                apiError(request, status: 409, code: "OWNER_CANNOT_LEAVE")
            }
        }
        let client = server.client(store: InMemoryTokenStore(tokens("a1", "r1")))

        let team = await #expect(throws: APIError.self) { try await client.leaveVault(vaultId: "v1") }
        #expect(team == APIError(status: 409, code: .teamMember, message: "m", teamIds: ["t1", "t2"]))

        let open = await #expect(throws: APIError.self) { try await client.createVerification(vaultId: "v1", userId: "u2") }
        #expect(open == APIError(status: 409, code: .verificationOpen, message: "m", verificationId: "x9"))

        let limit = await #expect(throws: APIError.self) {
            try await client.putAccess(vaultId: "v1", APIPutAccessRequest(principalType: .team, principalId: "t1", role: .viewer), proof: proof)
        }
        #expect(limit == APIError(status: 413, code: .limitExceeded, message: "m", limit: "access"))

        let owner = await #expect(throws: APIError.self) { try await client.leaveVault(vaultId: "v2") }
        #expect(owner?.code == .ownerCannotLeave && owner?.teamIds == nil)
    }
}
