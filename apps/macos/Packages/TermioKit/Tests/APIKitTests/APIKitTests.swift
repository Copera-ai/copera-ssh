@testable import APIKit
import Foundation
import Testing

@Suite struct ModelTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    @Test func configurationFromBundleWithoutKeyIsNil() {
        #expect(APIConfiguration.fromBundle(Bundle(for: MockURLProtocol.self), environment: [:]).baseURL == nil)
        #expect(APIConfiguration(origin: URL(string: "http://127.0.0.1:3000")).baseURL?.path() == "/public/v1/ssh")
    }

    @Test func lenientEnums() throws {
        #expect(try decode([APIRole].self, #"["owner","admin","viewer"]"#) == [.owner, .unknown, .viewer])
        #expect(try decode([APIVaultKind].self, #"["shared","team"]"#) == [.shared, .unknown])
        #expect(try decode([APIPlatform].self, #"["macos","ios","web"]"#) == [.macos, .unknown, .web])
        #expect(try decode([APIVerificationStatus].self, #"["completed","paused"]"#) == [.completed, .unknown])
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

    @Test func pairingDecode() throws {
        let pairing = try decode(APIPairingRequest.self, #"""
        {"id":"p1","deviceId":"d1","deviceName":"Mac","devicePublicKey":"P","commitment":"C","approverDeviceId":null,
         "approverPublicKey":null,"nonce":null,"grant":{"approverPublicKey":"A","wrap":"W"},"status":"approved","expiresAt":"t"}
        """#)
        #expect(pairing.grant == APIDeviceGrant(approverPublicKey: "A", wrap: "W"))
    }

    @Test func requestEncodingUsesContractFieldNames() throws {
        let body = try JSONEncoder().encode(APIRotateVaultRequest(
            fromKeyVersion: 1, keyVersion: 2, grants: [], pendingUserIds: ["u2"],
            items: [APIRotateItem(id: "i1", baseRev: 3, blob: "B")]
        ))
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(Set(object.keys) == ["fromKeyVersion", "keyVersion", "grants", "pendingUserIds", "items"])
        #expect(object["pendingUserIds"] as? [String] == ["u2"])
        let item = try #require((object["items"] as? [[String: Any]])?.first)
        #expect(Set(item.keys) == ["id", "baseRev", "blob"])
    }

    @Test func base64URLHasNoPadding() {
        #expect(Data([0xFB, 0xFF]).base64URLEncodedString() == "-_8")
        #expect(Data().base64URLEncodedString().isEmpty)
    }

    @Test func inMemoryTokenStoreRoundTrips() throws {
        let store = InMemoryTokenStore()
        let saved = tokens("a", "r")
        #expect(try store.load() == nil)
        try store.save(saved)
        #expect(try store.load() == saved)
        try store.clear()
        #expect(try store.load() == nil)
    }
}
