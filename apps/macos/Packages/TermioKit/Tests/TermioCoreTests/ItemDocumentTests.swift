import Foundation
@testable import TermioCore
import Testing

struct ItemDocumentTests {
    let vaultID = VaultID.random()

    /// Encodes, serialises to JSON bytes, parses back and decodes.
    private func roundTrip(_ item: VaultItem) throws -> VaultItem {
        let document = ItemDocument.encode(item)
        let data = try JSONEncoder().encode(document)
        let parsed = try JSONDecoder().decode([String: JSONValue].self, from: data)
        #expect(parsed == document)
        return ItemDocument.decode(parsed, id: item.id, vaultID: item.vaultID)
    }

    @Test func hostRoundTrip() throws {
        let host = Host(
            vaultID: vaultID, address: "web-01.example.com", label: "Web One", comment: "fixture", port: 2222,
            username: "deploy", password: "fixture-secret", keyID: .random(), startupCommand: "uptime",
            parentID: .random(), tags: ["prod", "web"], terminalTheme: "nord"
        )
        guard case var .host(decoded) = try roundTrip(.host(host)) else {
            Issue.record("expected a host")
            return
        }
        decoded.metadata = host.metadata
        #expect(decoded == host)
    }

    @Test(arguments: [0, -22, 65_536, 1e12]) func aPortOutOfRangeReadsAsNotSetAndStays(_ port: Double) {
        let fields: [String: JSONValue] = [
            "kind": .string("host"), "address": .string("192.0.2.12"), "name": .string("Prod"), "port": .number(port),
        ]
        guard case var .host(host) = ItemDocument.decode(fields, id: .random(), vaultID: vaultID) else {
            Issue.record("expected a host")
            return
        }
        #expect(host.port == nil)
        #expect(ItemDocument.encode(.host(host))["port"] == .number(port))
        host.port = 65_535
        #expect(ItemDocument.encode(.host(host))["port"] == .number(65_535))

        guard case let .group(group) = ItemDocument.decode(
            fields.merging(["kind": .string("group")]) { $1 }, id: .random(), vaultID: vaultID
        ) else {
            Issue.record("expected a group")
            return
        }
        #expect(group.port == nil && ItemDocument.encode(.group(group))["port"] == .number(port))

        let known = fields.merging([
            "kind": .string("knownHost"), "hostPattern": .string("192.0.2.12"), "keyType": .string("ssh-ed25519"), "publicKey": .string("AAAA"),
        ]) { $1 }
        guard case let .knownHost(entry) = ItemDocument.decode(known, id: .random(), vaultID: vaultID) else {
            Issue.record("expected a known host")
            return
        }
        #expect(entry.port == 22)
    }

    @Test func minimalHostOmitsUnsetFields() {
        let host = Host(vaultID: vaultID, address: "192.0.2.12", label: "  ", username: "", password: "")
        let document = ItemDocument.encode(.host(host))
        #expect(document == ["kind": .string("host"), "address": .string("192.0.2.12")])
    }

    @Test func groupRoundTrip() throws {
        let group = HostGroup(
            vaultID: vaultID, name: "Prod", parentID: .random(), port: 2200, username: "ops", password: "fixture-pw",
            keyID: .random()
        )
        guard case var .group(decoded) = try roundTrip(.group(group)) else {
            Issue.record("expected a group")
            return
        }
        decoded.metadata = group.metadata
        #expect(decoded == group)
    }

    @Test func keyRoundTrip() throws {
        let key = KeyItem(
            vaultID: vaultID, label: "Deploy Key", keyType: "ssh-ed25519", privateKey: "fixture-private",
            publicKey: "fixture-public", passphrase: "fixture-passphrase"
        )
        guard case var .key(decoded) = try roundTrip(.key(key)) else {
            Issue.record("expected a key")
            return
        }
        decoded.metadata = key.metadata
        #expect(decoded == key)
    }

    @Test func knownHostRoundTrip() throws {
        let knownHost = KnownHost(
            vaultID: vaultID, hostPattern: "web-01.example.com", port: 2222, keyType: "ssh-ed25519",
            publicKey: "AAAAfixture", addedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let document = ItemDocument.encode(.knownHost(knownHost))
        #expect(document["addedAt"] == .string("2027-01-15T08:00:00Z"))
        guard case var .knownHost(decoded) = try roundTrip(.knownHost(knownHost)) else {
            Issue.record("expected a known host")
            return
        }
        decoded.metadata = knownHost.metadata
        #expect(decoded == knownHost)
        #expect(decoded.displayName == "[web-01.example.com]:2222")
    }

    @Test func knownHostDefaultsPortAndAddedAt() throws {
        let document: [String: JSONValue] = [
            "kind": .string("knownHost"), "hostPattern": .string("198.51.100.7"), "keyType": .string("ssh-ed25519"),
            "publicKey": .string("AAAAfixture"),
        ]
        guard case let .knownHost(decoded) = ItemDocument.decode(document, id: .random(), vaultID: vaultID) else {
            Issue.record("expected a known host")
            return
        }
        #expect(decoded.port == 22)
        #expect(decoded.addedAt == Date(timeIntervalSince1970: 0))
        #expect(decoded.displayName == "198.51.100.7")
    }

    @Test func unknownFieldsArePreservedAndReEncoded() throws {
        let document: [String: JSONValue] = [
            "kind": .string("host"), "address": .string("web-01.example.com"),
            "jumpHostIds": .array([.string(ItemID.random().string)]),
            "agentForwarding": .bool(true),
            "env": .array([.object(["name": .string("LANG"), "value": .string("C")])]),
            "futureField": .null,
            "futureNumber": .number(1.5),
        ]
        guard case var .host(host) = ItemDocument.decode(document, id: .random(), vaultID: vaultID) else {
            Issue.record("expected a host")
            return
        }
        #expect(host.extras["agentForwarding"] == .bool(true))
        #expect(host.extras["futureField"] == .null)
        #expect(host.extras["kind"] == nil)
        #expect(host.extras["address"] == nil)

        host.label = "Edited"
        var expected = document
        expected["label"] = .string("Edited")
        #expect(ItemDocument.encode(.host(host)) == expected)
    }

    @Test func groupAndKeyExtrasPreserved() {
        let groupDoc: [String: JSONValue] = ["kind": .string("group"), "name": .string("Prod"), "color": .string("blue")]
        let keyDoc: [String: JSONValue] = [
            "kind": .string("key"), "label": .string("Deploy Key"), "keyType": .string("ssh-ed25519"),
            "privateKey": .string("p"), "publicKey": .string("q"), "comment": .string("fixture"),
        ]
        let group = ItemDocument.decode(groupDoc, id: .random(), vaultID: vaultID)
        let key = ItemDocument.decode(keyDoc, id: .random(), vaultID: vaultID)
        #expect(ItemDocument.encode(group) == groupDoc)
        #expect(ItemDocument.encode(key) == keyDoc)
    }

    @Test func nullReadsAsAbsent() {
        let document: [String: JSONValue] = [
            "kind": .string("host"), "address": .string("web-01.example.com"), "label": .null, "port": .null,
            "username": .null, "keyId": .null, "parentId": .null, "tags": .null,
        ]
        guard case let .host(host) = ItemDocument.decode(document, id: .random(), vaultID: vaultID) else {
            Issue.record("expected a host")
            return
        }
        #expect(host.label == nil && host.port == nil && host.username == nil)
        #expect(host.keyID == nil && host.parentID == nil && host.tags.isEmpty)
        #expect(host.extras.isEmpty)
        #expect(ItemDocument.encode(.host(host)) == ["kind": .string("host"), "address": .string("web-01.example.com")])
    }

    /// Regression: known fields of the wrong type stay in `extras` and survive decode → encode.
    @Test func malformedKnownFieldsSurviveRoundTrip() throws {
        let document: [String: JSONValue] = [
            "kind": .string("host"), "address": .string("a.example.com"), "keyId": .string("legacy-key-ref"),
            "port": .string("2222"), "tags": .array([.string("ok"), .number(1)]),
        ]
        guard case var .host(host) = ItemDocument.decode(document, id: .random(), vaultID: vaultID) else {
            Issue.record("expected a host")
            return
        }
        #expect(host.keyID == nil && host.port == nil && host.tags.isEmpty)
        #expect(host.extras["keyId"] == .string("legacy-key-ref"))
        #expect(ItemDocument.encode(.host(host)) == document)

        let key = ItemID.random()
        host.port = 2200
        host.keyID = key
        host.tags = ["fixed"]
        let edited = ItemDocument.encode(.host(host))
        #expect(edited["port"] == .number(2200))
        #expect(edited["keyId"] == .string(key.string))
        #expect(edited["tags"] == .array([.string("fixed")]))
    }

    @Test func malformedGroupFieldsSurviveRoundTrip() {
        let document: [String: JSONValue] = [
            "kind": .string("group"), "name": .string("Prod"), "parentId": .number(7), "username": .bool(true),
        ]
        let item = ItemDocument.decode(document, id: .random(), vaultID: vaultID)
        guard case let .group(group) = item else {
            Issue.record("expected a group")
            return
        }
        #expect(group.parentID == nil && group.username == nil)
        #expect(ItemDocument.encode(item) == document)
    }

    /// Regression: RFC 3339 dates with fractional seconds parse instead of falling back to 1970.
    @Test func fractionalAddedAtParses() throws {
        let document: [String: JSONValue] = [
            "kind": .string("knownHost"), "hostPattern": .string("a.example.com"), "port": .number(22),
            "keyType": .string("ssh-ed25519"), "publicKey": .string("AAAAfixture"),
            "addedAt": .string("2026-12-13T10:00:00.123Z"),
        ]
        guard case let .knownHost(knownHost) = ItemDocument.decode(document, id: .random(), vaultID: vaultID) else {
            Issue.record("expected a known host")
            return
        }
        let expected = try #require(ISO8601DateFormatter().date(from: "2026-12-13T10:00:00Z"))
        #expect(abs(knownHost.addedAt.timeIntervalSince(expected) - 0.123) < 0.001)
    }

    @Test func unknownKindIsKeptVerbatim() {
        let id = ItemID.random()
        let document: [String: JSONValue] = [
            "kind": .string("snippet"), "script": .string("echo fixture"), "nested": .object(["a": .array([.null])]),
        ]
        let item = ItemDocument.decode(document, id: id, vaultID: vaultID)
        #expect(item == .unknown(id: id, vaultID: vaultID, document: document))
        #expect(ItemDocument.encode(item) == document)
    }

    @Test func missingKindIsUnknown() {
        let document: [String: JSONValue] = ["address": .string("web-01.example.com")]
        let id = ItemID.random()
        #expect(ItemDocument.decode(document, id: id, vaultID: vaultID) == .unknown(id: id, vaultID: vaultID, document: document))
    }

    @Test(arguments: [
        ["kind": JSONValue.string("host"), "label": .string("No address")],
        ["kind": .string("host"), "address": .number(10)],
        ["kind": .string("group")],
        ["kind": .string("key"), "label": .string("Deploy Key")],
        ["kind": .string("knownHost"), "hostPattern": .string("web-01.example.com"), "keyType": .string("ssh-ed25519")],
    ])
    func malformedKnownKindIsUnknown(_ document: [String: JSONValue]) {
        let id = ItemID.random()
        let item = ItemDocument.decode(document, id: id, vaultID: vaultID)
        #expect(item == .unknown(id: id, vaultID: vaultID, document: document))
        #expect(ItemDocument.encode(item) == document)
    }

    @Test func decodedItemsCarryGivenIdentity() {
        let id = ItemID.random()
        let item = ItemDocument.decode(["kind": .string("group"), "name": .string("Prod")], id: id, vaultID: vaultID)
        #expect(item.id == id)
        #expect(item.vaultID == vaultID)
    }
}

struct JSONValueTests {
    @Test func decodesEveryShape() throws {
        let json = #"{"a":1,"b":true,"c":1.5,"d":null,"e":[1,"x"],"f":{"g":"h"},"z":0}"#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        let expected: JSONValue = .object([
            "a": .number(1), "b": .bool(true), "c": .number(1.5), "d": .null,
            "e": .array([.number(1), .string("x")]), "f": .object(["g": .string("h")]), "z": .number(0),
        ])
        #expect(value == expected)
    }

    @Test func integersEncodeWithoutFraction() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let value: JSONValue = .object(["port": .number(2222), "ratio": .number(0.5), "flag": .bool(false)])
        let text = String(bytes: try encoder.encode(value), encoding: .utf8)
        #expect(text == #"{"flag":false,"port":2222,"ratio":0.5}"#)
    }

    @Test func accessors() {
        #expect(JSONValue.number(22).intValue == 22)
        #expect(JSONValue.number(22.5).intValue == nil)
        #expect(JSONValue.string("22").intValue == nil)
        #expect(JSONValue.string("x").stringValue == "x")
        #expect(JSONValue.bool(true).boolValue == true)
        #expect(JSONValue.null.stringValue == nil)
        #expect(JSONValue.array([.null]).arrayValue == [.null])
    }
}
