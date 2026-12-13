import CryptoKit
import Foundation
import Testing
@testable import VaultCrypto

/// Re-derives every output of `item.json` and `rotation.json`.
@Suite struct ItemVectorTests {
    @Test func item() throws {
        var kinds: Set<String> = []
        for vector in try VectorFile.load("item") {
            switch vector.op {
            case "pad":
                vector.run {
                    let fill = try #require(vector.data("fill").first)
                    let length = try vector.int("length")
                    let padded = try ItemPadding.pad(Data(repeating: fill, count: length))
                    let output = try #require(vector.output)
                    #expect(padded.count == output["paddedLength"]?.intValue)
                    #expect(padded.count - 4 - length == output["paddingLength"]?.intValue)
                    #expect(try Primitives.sha256(padded) == vector.out("paddedSha256"))
                    if output["padded"] != nil { #expect(try padded == vector.out("padded")) }
                    #expect(padded.count.isMultiple(of: 64))
                    #expect(try ItemPadding.unpad(padded).count == length)
                }
            case "unpad":
                vector.run {
                    let content = try ItemPadding.unpad(vector.data("padded"))
                    #expect(try content == vector.out("content"))
                }
            case "seal":
                var inserted: [String] = []
                vector.run {
                    let cipher = try ItemCipher(
                        vaultId: vector.oid("vaultId"), vaultKey: VaultKey(bytes: vector.data("vk"), keyVersion: vector.int("keyVersion"))
                    )
                    let itemId = try vector.itemId("itemId")
                    let json = Data(try vector.string("json").utf8)
                    let padded = try ItemPadding.pad(json)
                    #expect(try padded == vector.out("padded"))
                    #expect(try cipher.vaultKey.itemKey.rawBytes == vector.out("itemKey"))
                    let sealed = try cipher.sealPadded(padded, itemId: itemId, nonce: AES.GCM.Nonce(data: vector.data("nonce")))
                    #expect(try sealed.blob == vector.out("blob"))
                    #expect(sealed.blob.count == padded.count + 29)
                    // Parse rather than compare JSON: the parsed object re-encodes to the same text.
                    let item = try cipher.open(sealed)
                    #expect(item.encoded() == json)
                    inserted.append(item.kind.rawValue)
                }
                kinds.formUnion(inserted)
            case "open":
                vector.run {
                    let cipher = try ItemCipher(
                        vaultId: vector.oid("vaultId"), vaultKey: VaultKey(bytes: vector.data("vk"), keyVersion: vector.int("keyVersion"))
                    )
                    let sealed = try SealedItem(id: vector.itemId("itemId"), keyVersion: vector.int("keyVersion"), blob: vector.data("blob"))
                    let item = try cipher.open(sealed)
                    let expected = try ItemPlaintext(json: Data(vector.outString("json").utf8))
                    #expect(item == expected)
                }
            default: Issue.record("unknown op \(vector.op)")
            }
        }
        #expect(kinds == ["host", "group", "key", "knownHost", "snippet"])
    }

    @Test func rotation() throws {
        for vector in try VectorFile.load("rotation") {
            switch vector.op {
            case "rotate": try verifyRotation(vector)
            case "checkItem":
                vector.run { try KeyVersionPolicy.checkItem(itemKeyVersion: vector.int("itemKeyVersion"), vaultKeyVersion: vector.int("vaultKeyVersion")) }
            case "classifyItem":
                vector.run {
                    let readiness = try KeyVersionPolicy.classifyItem(
                        itemKeyVersion: vector.int("itemKeyVersion"), vaultKeyVersion: vector.int("vaultKeyVersion"),
                        localMaxKeyVersion: vector.int("localMaxKeyVersion")
                    )
                    let name = readiness == .openable ? "openable" : "awaiting-newer-grant"
                    #expect(try name == vector.outString("readiness"))
                }
            case "acceptGrant":
                vector.run {
                    let next = try KeyVersionPolicy.acceptGrant(keyVersion: vector.int("keyVersion"), localMaxKeyVersion: vector.int("localMaxKeyVersion"))
                    #expect(next == vector.output?["localMaxKeyVersion"]?.intValue)
                }
            default: Issue.record("unknown op \(vector.op)")
            }
        }
    }

    private func verifyRotation(_ vector: VectorCase) throws {
        let vaultId = try vector.oid("vaultId")
        let current = try VaultKey(bytes: vector.data("vk"), keyVersion: vector.int("keyVersion"))
        let next = try VaultKey(bytes: vector.data("newVk"), keyVersion: vector.int("newKeyVersion"))
        let items = try #require(vector.input["items"]?.arrayValue).map { value in
            let object = try #require(value.objectValue)
            return try SealedItem(
                id: ItemId(#require(object["itemId"]?.stringValue)), keyVersion: current.keyVersion,
                blob: VectorCase.data(object, "blob", vector.name)
            )
        }
        let recipients = try #require(vector.input["recipients"]?.arrayValue).map { value in
            let object = try #require(value.objectValue)
            return try VaultRotation.Recipient(
                userId: ObjectId(#require(object["userId"]?.stringValue)), publicKey: VectorCase.data(object, "publicKey", vector.name)
            )
        }
        var nonces = try #require(vector.input["nonces"]?.arrayValue).map { try AES.GCM.Nonce(data: hexValue($0)) }.makeIterator()
        var ephemerals = try #require(vector.input["ephemeralPrivates"]?.arrayValue).map { Fixed.ephemeral(try hexValue($0)) }.makeIterator()
        let owner = Fixed.identity(try vector.data("ownerPrivate"))
        let result = try VaultRotation.rotate(
            vaultId: vaultId, current: current, next: next, liveItems: items, recipients: recipients, owner: owner,
            ownerId: vector.oid("ownerId"), nonces: { nonces.next()! }, ephemerals: { ephemerals.next()! }
        )
        #expect(nonces.next() == nil && ephemerals.next() == nil, "every nonce and ephemeral is consumed")
        let output = try #require(vector.output)
        let expectedItems = try #require(output["items"]?.arrayValue).map { try #require($0.objectValue) }
        let oldCipher = ItemCipher(vaultId: vaultId, vaultKey: current)
        let newCipher = ItemCipher(vaultId: vaultId, vaultKey: next)
        for (index, sealed) in result.items.enumerated() {
            let expected = expectedItems[index]
            #expect(sealed.blob == (try VectorCase.data(expected, "blob", vector.name)))
            #expect(sealed.keyVersion == next.keyVersion)
            let padded = try VectorCase.data(expected, "padded", vector.name)
            #expect(try oldCipher.openPadded(items[index]).data == padded, "padded bytes before")
            #expect(try newCipher.openPadded(sealed).data == padded, "padded bytes after")
        }
        let expectedGrants = try #require(output["grants"]?.arrayValue).map { try #require($0.objectValue) }
        for (index, grant) in result.grants.enumerated() {
            let expected = expectedGrants[index]
            #expect(grant.userId.string == expected["userId"]?.stringValue)
            #expect(grant.keyVersion == expected["keyVersion"]?.intValue)
            #expect(grant.granterId.string == expected["granterId"]?.stringValue)
            #expect(grant.ephemeralPublicKey == (try VectorCase.data(expected, "ephemeralPublicKey", vector.name)))
            #expect(grant.wrap == (try VectorCase.data(expected, "wrap", vector.name)))
        }
        #expect(result.grants.count == recipients.count)
    }
}

private func hexValue(_ value: JSONValue) throws -> Data {
    let string = try #require(value.stringValue)
    return try #require(Data(hex: string))
}
