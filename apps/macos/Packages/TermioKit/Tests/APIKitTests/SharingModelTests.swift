@testable import APIKit
import Foundation
import Testing

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
}

@Suite struct SharingModelTests {
    @Test func memberDecodesOwnRecordAndOtherWithNulls() throws {
        let own = try decode(APIMember.self, sampleOwnMemberJSON)
        #expect(own.role == .owner && own.state == .active && own.sources.isEmpty)
        #expect(own.identityPublicKey == "IK1" && own.grantedAt != nil && own.pin == nil)
        #expect(own.grant == APIVaultGrant(userId: "u1", keyVersion: 3, granterId: "u0", ephemeralPublicKey: "E", wrap: "W"))

        let other = try decode(APIMember.self, samplePendingMemberJSON)
        #expect(other.role == .editor && other.state == .pending)
        #expect(other.identityPublicKey == nil && other.grantedAt == nil && other.grant == nil)
        #expect(other.pin == APIPin(kind: .tofu, pin: "PIN", updatedAt: "t"))
        #expect(other.sources == [
            APISource(principalType: .team, principalId: "t1", name: "Ops", role: .editor),
            APISource(principalType: .user, principalId: "u2", name: "Bob", role: .viewer),
        ])
    }

    @Test func vaultDecodes() throws {
        let vault = try decode(APIVault.self, sampleVaultJSON)
        #expect(vault.kind == .shared && vault.keyVersion == 3 && vault.changeSeq == 42)
        #expect(vault.rotationPending && vault.memberCount == 2 && vault.pendingCount == 1)
        #expect(vault.me == (try decode(APIMember.self, sampleOwnMemberJSON)))
    }

    @Test func accessEntryDecodesUserAndTeam() throws {
        let user = try decode(APIAccessEntry.self, sampleAccessUserJSON)
        #expect(user == APIAccessEntry(principalType: .user, principalId: "u2", name: "Bob", role: .viewer, addedBy: "u1", addedAt: "t"))
        let team = try decode(APIAccessEntry.self, sampleAccessTeamJSON)
        #expect(team.principalType == .team && team.role == .manager && team.memberCount == 12)
    }

    @Test func verificationDecodesPendingAndRevealed() throws {
        let fresh = try decode(APIVerification.self, sampleVerificationJSON)
        #expect(fresh == APIVerification(
            id: "x1", vaultId: "v1", vaultName: "Team", initiatorId: "u1", initiatorName: "Ann",
            responderId: "u2", responderName: "Bob", initiatorPublicKey: "IK1", status: .pending,
            createdAt: "t0", expiresAt: "t7"
        ))
        #expect(fresh.status.isOpen)

        let revealed = try decode(APIVerification.self, sampleRevealedVerificationJSON)
        #expect(revealed.round == 2 && revealed.status == .revealed && revealed.status.isOpen)
        #expect(revealed.responderPublicKey == "IK1" && revealed.commitment == "C")
        #expect(revealed.initiatorNonce == "NO" && revealed.responderNonce == "NI")
        #expect(revealed.initiatorConfirmed && !revealed.responderConfirmed && revealed.roundExpiresAt == "t1")

        let list = try decode(APIVerifications.self, #"{"incoming":[\#(sampleRevealedVerificationJSON)],"outgoing":[]}"#)
        #expect(list.incoming.map(\.id) == ["x2"] && list.outgoing.isEmpty)
    }

    @Test func verificationStatusIsOpen() {
        let open: [APIVerificationStatus] = [.pending, .accepted, .responded, .revealed]
        for status in APIVerificationStatus.allCases {
            #expect(status.isOpen == open.contains(status), "\(status)")
        }
    }

    @Test func pageDecodesNextCursorStringNullAndMissing() throws {
        let member = #"{"userId":"u1","name":"Ann","email":"ann@example.com","hasKeys":true}"#
        let page = try decode(APIPage<APIDirectoryMember>.self, #"{"items":[\#(member)],"nextCursor":"c2"}"#)
        #expect(page == APIPage(items: [APIDirectoryMember(userId: "u1", name: "Ann", email: "ann@example.com", hasKeys: true)], nextCursor: "c2"))
        let last = try decode(APIPage<APIDirectoryTeam>.self, #"{"items":[{"teamId":"t1","name":"Ops","memberCount":12}],"nextCursor":null}"#)
        #expect(last.nextCursor == nil && last.items == [APIDirectoryTeam(teamId: "t1", name: "Ops", memberCount: 12)])
        #expect(try decode(APIPage<APIDirectoryTeam>.self, #"{"items":[]}"#).nextCursor == nil)
    }

    @Test func lenientEnumsMapUnknownValues() throws {
        #expect(try decode([APIRole].self, #"["owner","manager","editor","viewer","admin"]"#) == [.owner, .manager, .editor, .viewer, .unknown])
        #expect(try decode([APIMemberState].self, #"["pending","active","invited"]"#) == [.pending, .active, .unknown])
        #expect(try decode([APIVaultKind].self, #"["personal","shared","team"]"#) == [.personal, .shared, .unknown])
        #expect(try decode([APIPinKind].self, #"["verified","tofu","signed"]"#) == [.verified, .tofu, .unknown])
        #expect(try decode([APIPrincipalType].self, #"["user","team","group"]"#) == [.user, .team, .unknown])
        #expect(
            try decode([APIVerificationStatus].self, #"["accepted","responded","declined","cancelled","expired","paused"]"#)
                == [.accepted, .responded, .declined, .cancelled, .expired, .unknown]
        )
        let reasons = #"["access-changed","grant-needed","member-granted","owner-changed","invite-accepted"]"#
        #expect(try decode([APIMembershipReason].self, reasons) == [.accessChanged, .grantNeeded, .memberGranted, .ownerChanged, .unknown])
    }

    @Test func unknownEnumValuesInsideRecordsDoNotFailDecoding() throws {
        let json = samplePendingMemberJSON
            .replacingOccurrences(of: #""role":"editor","state":"pending""#, with: #""role":"superuser","state":"frozen""#)
            .replacingOccurrences(of: #""principalType":"team""#, with: #""principalType":"group""#)
            .replacingOccurrences(of: #""kind":"tofu""#, with: #""kind":"signed""#)
        let member = try decode(APIMember.self, json)
        #expect(member.role == .unknown && member.state == .unknown)
        #expect(member.sources.first?.principalType == .unknown && member.pin?.kind == .unknown)
        let verification = try decode(APIVerification.self, sampleVerificationJSON.replacingOccurrences(of: #""pending""#, with: #""paused""#))
        #expect(verification.status == .unknown && !verification.status.isOpen)
    }

    @Test func roleCapabilities() {
        let expected: [APIRole: (manager: Bool, write: Bool)] = [
            .owner: (true, true), .manager: (true, true), .editor: (false, true), .viewer: (false, false), .unknown: (false, false),
        ]
        for role in APIRole.allCases {
            let want = expected[role]
            #expect(want != nil, "\(role)")
            #expect(role.isManagerOrAbove == want?.manager, "\(role)")
            #expect(role.canWrite == want?.write, "\(role)")
        }
    }

    @Test func requestBodiesUseContractFieldNames() throws {
        func keys(_ value: some Encodable) throws -> Set<String> {
            let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any]
            return Set(try #require(object).keys)
        }
        #expect(try keys(APIPutAccessRequest(principalType: .team, principalId: "t1", role: .editor)) == ["principalType", "principalId", "role"])
        let grant = try decode(APIVaultGrant.self, sampleGrantJSON)
        #expect(try keys(grant) == ["userId", "keyVersion", "granterId", "ephemeralPublicKey", "wrap"])
        #expect(try keys(APICreateVaultRequest(id: "v1", name: "P", kind: .shared, grant: grant)) == ["id", "name", "kind", "grant"])
        // Lenient enums encode their raw value.
        let body = try JSONEncoder().encode(APIPutAccessRequest(principalType: .team, principalId: "t1", role: .manager))
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: String])
        #expect(object == ["principalType": "team", "principalId": "t1", "role": "manager"])
    }

    @Test func newErrorCodesDecodeAndRemovedOnesAreUnknown() throws {
        let codes = try decode([APIErrorCode].self, #"""
        ["MANAGER_ONLY","PENDING_MEMBER","INVALID_PRINCIPAL","MEMBER_STATE","ROTATION_PENDING","TEAM_MEMBER",
         "OWNER_CANNOT_LEAVE","VERIFICATION_OPEN","VERIFICATION_STATE","VERIFICATION_EXPIRED",
         "ALREADY_MEMBER","USER_NOT_FOUND","INVITE_STATE"]
        """#)
        #expect(codes == [
            .managerOnly, .pendingMember, .invalidPrincipal, .memberState, .rotationPending, .teamMember,
            .ownerCannotLeave, .verificationOpen, .verificationState, .verificationExpired, .unknown, .unknown, .unknown,
        ])
        for code in APIErrorCode.allCases {
            #expect(APIError(status: 409, code: code).errorDescription?.isEmpty == false, "\(code)")
        }
        #expect(APIError(status: 413, code: .limitExceeded, limit: "access").errorDescription?.contains("people and teams") == true)
        #expect(APIError(status: 413, code: .limitExceeded, limit: "vaults").errorDescription?.contains("shared vaults") == true)
        #expect(APIError(status: 413, code: .limitExceeded, limit: "rows").errorDescription?.contains("maximum number of items") == true)
    }
}

@Suite struct SharingSyncEventTests {
    private func map(_ event: String, _ data: String) -> SyncEvent? {
        APIClient.syncEvent(from: ServerSentEvent(event: event, data: data))
    }

    @Test func verificationEventCarriesRound() {
        #expect(map("verification", #"{"id":"x1","vaultId":"v1","status":"accepted","round":2}"#)
            == .verification(id: "x1", vaultId: "v1", status: .accepted, round: 2))
        #expect(map("verification", #"{"id":"x1","vaultId":"v1","status":"brand-new","round":1}"#)
            == .verification(id: "x1", vaultId: "v1", status: .unknown, round: 1))
        // `round` is required by the contract.
        #expect(map("verification", #"{"id":"x1","vaultId":"v1","status":"pending"}"#) == nil)
        // The pre-contract `invite` event is ignored.
        #expect(map("invite", #"{"id":"i1","vaultId":"v1","status":"pending"}"#) == nil)
    }

    @Test func everyMembershipReasonMaps() {
        for reason in APIMembershipReason.allCases where reason != .unknown {
            let event = map("membership", #"{"vaultId":"v1","reason":"\#(reason.rawValue)","userId":"u2"}"#)
            #expect(event == .membership(vaultId: "v1", reason: reason, userId: "u2"), "\(reason)")
        }
        #expect(map("membership", #"{"vaultId":"v1","reason":"owner-changed","userId":"u3"}"#)
            == .membership(vaultId: "v1", reason: .ownerChanged, userId: "u3"))
        #expect(map("membership", #"{"vaultId":"v1","reason":"rotated","userId":null}"#)
            == .membership(vaultId: "v1", reason: .rotated, userId: nil))
    }
}
