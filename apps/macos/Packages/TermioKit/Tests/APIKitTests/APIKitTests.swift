@testable import APIKit
import Foundation
import Testing

@Suite struct ModelTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    @Test func configurationFromBundleWithoutKeyIsNil() {
        #expect(APIConfiguration.fromBundle(Bundle(for: MockURLProtocol.self)).baseURL == nil)
        #expect(APIConfiguration(baseURL: URL(string: "http://127.0.0.1:3000/api")).baseURL?.path() == "/api")
    }

    @Test func lenientEnums() throws {
        #expect(try decode([APIRole].self, #"["owner","admin","viewer"]"#) == [.owner, .unknown, .viewer])
        #expect(try decode([APIVaultKind].self, #"["shared","team"]"#) == [.shared, .unknown])
        #expect(try decode([APIPlatform].self, #"["macos","ios","web"]"#) == [.macos, .unknown, .web])
        #expect(try decode([APIInvitationStatus].self, #"["completed","paused"]"#) == [.completed, .unknown])
        #expect(try decode([APIPairingStatus].self, #"["approved","weird"]"#) == [.approved, .unknown])
        #expect(try decode([APIMembershipReason].self, #"["member-added","renamed"]"#) == [.memberAdded, .unknown])
        #expect(try decode([APIErrorCode].self, #"["READ_ONLY","NOPE"]"#) == [.readOnly, .unknown])
    }

    @Test func deviceListWithUnknownPlatformAndExtraFields() throws {
        let devices = try decode([APIDevice].self, #"""
        [{"id":"d1","name":"Mac","platform":"linux","appVersion":null,"lastSeenAt":"t","createdAt":"t",
          "current":true,"hasGrant":false,"signedIn":true,"futureField":42}]
        """#)
        #expect(devices.first?.platform == .unknown)
        #expect(devices.first?.appVersion == nil)
    }

    @Test func invitationAndPairingDecode() throws {
        let invite = try decode(APIInvitation.self, #"""
        {"id":"i1","vaultId":"v1","vaultName":"Team","role":"editor","inviterId":"u1","inviterEmail":"a@b.c",
         "inviteeEmail":"b@b.c","inviteeId":null,"ownerPublicKey":"P","inviteePublicKey":null,"commitment":null,
         "ownerNonce":null,"inviteeNonce":null,"status":"pending","createdAt":"t","expiresAt":"t","roundExpiresAt":null}
        """#)
        #expect(invite.role == .editor && invite.status == .pending && invite.inviteeId == nil)

        let pairing = try decode(APIPairingRequest.self, #"""
        {"id":"p1","deviceId":"d1","deviceName":"Mac","devicePublicKey":"P","commitment":"C","approverDeviceId":null,
         "approverPublicKey":null,"nonce":null,"grant":{"approverPublicKey":"A","wrap":"W"},"status":"approved","expiresAt":"t"}
        """#)
        #expect(pairing.grant == APIDeviceGrant(approverPublicKey: "A", wrap: "W"))
    }

    @Test func requestEncodingUsesContractFieldNames() throws {
        let body = try JSONEncoder().encode(APIRotateVaultRequest(
            fromKeyVersion: 1, keyVersion: 2, removeUserIds: ["u2"],
            grants: [], items: [APIRotateItem(id: "i1", baseRev: 3, blob: "B")]
        ))
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(Set(object.keys) == ["fromKeyVersion", "keyVersion", "removeUserIds", "grants", "items"])
    }

    @Test func base64URLHasNoPadding() {
        #expect(Data([0xFB, 0xFF]).base64URLEncodedString() == "-_8")
        #expect(Data().base64URLEncodedString().isEmpty)
    }

    @Test func inMemoryTokenStoreRoundTrips() throws {
        let store = InMemoryTokenStore()
        #expect(try store.load() == nil)
        try store.save(tokens("a", "r"))
        #expect(try store.load() == tokens("a", "r"))
        try store.clear()
        #expect(try store.load() == nil)
    }
}
