import CryptoKit
import Foundation
import Testing
@testable import VaultCrypto

@Suite struct JSONTests {
    @Test func roundTripKeepsOrderAndLexemes() throws {
        let text = #"{"z":1,"a":[true,false,null,-0.5e+10,"\u00e9\n\"\\"],"m":{"k":{}},"n":0,"e":[],"u":"ü/"}"#
        let value = try JSONValue.parse(Data(text.utf8))
        #expect(try #require(value.objectValue).keys == ["z", "a", "m", "n", "e", "u"])
        #expect(utf8(value.encoded()) == #"{"z":1,"a":[true,false,null,-0.5e+10,"é\n\"\\"],"m":{"k":{}},"n":0,"e":[],"u":"ü/"}"#)
        #expect(try JSONValue.parse(value.encoded()) == value)
        #expect(try JSONValue.parse(Data(" \n[ 1 , 2 ]\t".utf8)) == .array([.number("1"), .number("2")]))
        #expect(try JSONValue.parse(Data(#""\ud83d\ude00""#.utf8)) == .string("😀"))
        #expect(utf8(JSONValue.string("\u{01}").encoded()) == #""\u0001""#)
    }

    @Test(arguments: [
        #"{"a":1,"a":2}"#, "[1,]", "{\"a\" 1}", "01", "1.", "-", "+1", "nul", "\"\u{01}\"", #""\x""#, #""\ud800""#, "[1] 2", "", "{", "\"abc",
        String(repeating: "[", count: 70) + String(repeating: "]", count: 70),
    ])
    func rejectsInvalidJSON(text: String) {
        expectCryptoError("invalid-input", "\(text)") { _ = try JSONValue.parse(Data(text.utf8)) }
    }

    @Test func rejectsInvalidUTF8() {
        expectCryptoError("invalid-input") { _ = try JSONValue.parse(Data([0x22, 0xC3, 0x28, 0x22])) }
    }

    @Test func intValueIsStrict() {
        #expect(JSONValue.number("22").intValue == 22)
        #expect(JSONValue.number("22.0").intValue == nil)
        #expect(JSONValue.number("2e1").intValue == nil)
        #expect(JSONValue.number("99999999999999999999").intValue == nil)
    }
}

@Suite struct ItemPlaintextTests {
    let hostJSON = #"{"kind":"host","address":"10.0.0.5","port":2222,"label":null,"x-new":{"deep":[1,2]},"tags":["a"],"keyId":"AAECAwQFBgcICQoLDA0ODw"}"#

    @Test func editsKeepUnknownFields() throws {
        var item = try ItemPlaintext(json: Data(hostJSON.utf8))
        #expect(item.kind == .host)
        #expect(item.string("label") == nil, "null reads as absent")
        item.set("username", string: "root")
        item.set("port", int: nil)
        item.set("label", string: "Web")
        let reparsed = try ItemPlaintext(json: item.encoded())
        #expect(reparsed.object.keys == ["kind", "address", "label", "x-new", "tags", "keyId", "username"])
        #expect(reparsed["x-new"] == item["x-new"])
        let host = try #require(HostView(reparsed))
        #expect(host.address == "10.0.0.5" && host.port == nil && host.username == "root" && host.displayName == "Web")
        #expect(host.keyId == Fixed.itemId && host.tags == ["a"])
    }

    @Test func viewsRequireTheirFields() throws {
        #expect(HostView(try ItemPlaintext(json: Data(#"{"kind":"host"}"#.utf8))) == nil)
        #expect(HostView(try ItemPlaintext(json: Data(#"{"kind":"host","address":"h","port":70000}"#.utf8)))?.port == nil)
        #expect(GroupView(try ItemPlaintext(json: Data(#"{"kind":"group","name":"G"}"#.utf8)))?.name == "G")
        #expect(KeyView(try ItemPlaintext(json: Data(#"{"kind":"key","label":"k","keyType":"ssh-ed25519","privateKey":"p"}"#.utf8))) == nil)
        let knownJSON = #"{"kind":"knownHost","hostPattern":"h","port":22,"keyType":"t","publicKey":"AAAA","addedAt":"2026-12-13T10:00:00Z"}"#
        let known = try ItemPlaintext(json: Data(knownJSON.utf8))
        #expect(KnownHostView(known)?.port == 22)
        #expect(HostView(known) == nil)
    }

    @Test func unknownKindsPassThrough() throws {
        let text = #"{"kind":"snippet","body":"x","n":1.50}"#
        let item = try ItemPlaintext(json: Data(text.utf8))
        #expect(item.kind == .unknown("snippet"))
        #expect(item.encoded() == Data(text.utf8))
    }

    @Test(arguments: [#"[]"#, #"{"name":"x"}"#, #"{"kind":3}"#, #"{"kind":null}"#])
    func itemsNeedAStringKind(text: String) {
        expectCryptoError("invalid-input") { _ = try ItemPlaintext(json: Data(text.utf8)) }
    }

    @Test func sealOpenThroughCipher() throws {
        let cipher = ItemCipher(vaultId: Fixed.vaultId, vaultKey: Fixed.vaultKey())
        let item = try ItemPlaintext(json: Data(hostJSON.utf8))
        let sealed = try cipher.seal(item, itemId: Fixed.itemId)
        #expect(try cipher.open(sealed) == item)
        let other = ItemCipher(vaultId: Fixed.otherVaultId, vaultKey: Fixed.vaultKey())
        expectCryptoError("authentication") { _ = try other.open(sealed) }
        var moved = sealed
        moved.id = Fixed.otherItemId
        expectCryptoError("authentication") { _ = try cipher.open(moved) }
        var relabeled = sealed
        relabeled.keyVersion = 2
        expectCryptoError("invalid-input") { _ = try cipher.open(relabeled) }
    }
}

@Suite struct RotationTests {
    @Test func rotationReSealsRawBytesAndGrantsEveryone() throws {
        let owner = Fixed.identity(Fixed.identityOwner)
        let invitee = Fixed.identity(Fixed.identityInvitee)
        let ownerAccount = Fixed.accountKey()
        let current = Fixed.vaultKey()
        let cipher = ItemCipher(vaultId: Fixed.vaultId, vaultKey: current)
        // A padded payload this client could not even parse as an item survives untouched.
        let opaque = try ItemPadding.pad(Data(#"{"kind":"future","blob":[1,2,3],"z":"\u00e9"}"#.utf8))
        let items = try [
            cipher.seal(ItemPlaintext(json: Data(#"{"kind":"host","address":"a"}"#.utf8)), itemId: Fixed.itemId),
            cipher.sealPadded(opaque, itemId: Fixed.otherItemId),
        ]
        let memberPin = try Pin.seal(accountKey: ownerAccount, vaultId: Fixed.vaultId, subjectUserId: Fixed.inviteeId, subjectPublicKey: invitee.publicKeyData)
        let recipients = try [
            VaultRotation.Recipient(userId: Fixed.ownerId, publicKey: owner.publicKeyData),
            VaultRotation.Recipient.pinned(userId: Fixed.inviteeId, memberPin: memberPin, accountKey: ownerAccount, vaultId: Fixed.vaultId),
        ]
        let result = try VaultRotation.rotate(
            vaultId: Fixed.vaultId, current: current, liveItems: items, recipients: recipients, owner: owner, ownerId: Fixed.ownerId
        )
        #expect(result.vaultKey.keyVersion == 2)
        let newCipher = ItemCipher(vaultId: Fixed.vaultId, vaultKey: result.vaultKey)
        #expect(try newCipher.openPadded(result.items[1]).data == opaque)
        #expect(result.items.allSatisfy { $0.keyVersion == 2 })
        expectCryptoError("invalid-input") { _ = try cipher.openPadded(result.items[0]) }
        let staleCipher = try ItemCipher(vaultId: Fixed.vaultId, vaultKey: VaultKey(bytes: Fixed.vk, keyVersion: 2))
        expectCryptoError("authentication", "old VK cannot open re-sealed items") { _ = try staleCipher.openPadded(result.items[0]) }
        let ownerPin = try Pin.seal(
            accountKey: Fixed.accountKey(Fixed.mkInvitee), vaultId: Fixed.vaultId, subjectUserId: Fixed.ownerId, subjectPublicKey: owner.publicKeyData
        )
        let inviteeKey = try result.grants[1].open(
            vaultId: Fixed.vaultId, member: invitee, memberId: Fixed.inviteeId,
            trustAnchor: .ownerPin(ownerPin, ownerId: Fixed.ownerId, accountKey: Fixed.accountKey(Fixed.mkInvitee))
        )
        #expect(inviteeKey.rawBytes == result.vaultKey.rawBytes && inviteeKey.keyVersion == 2)
        #expect(try result.grants[0].open(vaultId: Fixed.vaultId, member: owner, memberId: Fixed.ownerId, trustAnchor: .selfGranted).keyVersion == 2)
    }
}

@Suite struct KeyStoreTests {
    @Test func inMemoryStore() throws {
        let store = InMemoryKeyStore()
        #expect(try store.loadDeviceKey() == nil && store.loadAccountKey() == nil)
        try store.saveDeviceKey(Fixed.deviceKey(Fixed.deviceKeyD))
        try store.saveAccountKey(StoredAccountKey(userId: Fixed.ownerId, deviceId: Fixed.deviceD, accountKey: Fixed.accountKey()))
        #expect(try store.loadDeviceKey()?.publicKeyData == Fixed.publicKey(Fixed.deviceKeyD))
        #expect(try store.loadAccountKey()?.accountKey.rawBytes == Fixed.mk)
        try store.deleteAll()
        #expect(try store.loadDeviceKey() == nil && store.loadAccountKey() == nil)
    }

    @Test func keychainServiceIsTheProtocolConstant() {
        #expect(KeychainKeyStore().service == "dev.christiancuri.Termio.keys")
    }

    /// Live round trip against the real keychain and Secure Enclave. Opt in with
    /// `TERMIO_LIVE_KEYCHAIN=1`; uses a separate test service and deletes what it creates.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TERMIO_LIVE_KEYCHAIN"] == "1"))
    func liveKeychainRoundTrip() throws {
        // Unsigned `swift test` binaries cannot use the data-protection keychain.
        let store = KeychainKeyStore(service: VaultCrypto.keychainService + ".live-test", useDataProtectionKeychain: false)
        defer { try? store.deleteAll() }
        let device = try DeviceKey.generate()
        #expect(device.kind == .secureEnclave || !SecureEnclave.isAvailable, "uses the Secure Enclave when the Mac has one")
        try store.saveDeviceKey(device)
        try store.saveAccountKey(StoredAccountKey(userId: Fixed.ownerId, deviceId: Fixed.deviceD, accountKey: Fixed.accountKey()))
        let loaded = try #require(try store.loadDeviceKey())
        #expect(loaded.kind == device.kind && loaded.publicKeyData == device.publicKeyData)
        let grant = try DeviceGrant.create(accountKey: Fixed.accountKey(), deviceId: Fixed.deviceD, devicePublicKey: loaded.publicKeyData)
        let opened = try DeviceGrant.open(wrap: grant.wrap, approverPublicKey: grant.approverPublicKey, deviceKey: loaded, deviceId: Fixed.deviceD)
        #expect(opened.rawBytes == Fixed.mk)
        #expect(try store.loadAccountKey()?.accountKey.rawBytes == Fixed.mk)
        try store.deleteAll()
        #expect(try store.loadDeviceKey() == nil && store.loadAccountKey() == nil)
    }
}
