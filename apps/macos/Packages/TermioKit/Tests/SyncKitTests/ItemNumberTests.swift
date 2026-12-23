import Foundation
@testable import SyncKit
import TermioCore
import Testing
import VaultCrypto

/// Fields this app does not know keep their value when an item is saved, every digit included
/// (`docs/E2E-vaults.md` §8.2).
@Suite struct ItemNumberTests {
    static let lexemes = [
        "0", "-1", "22", "9007199254740993", "-9007199254740993", "18446744073709551615", "123456789012345678901234567890",
        "0.1", "1.5", "3.14159265358979323846", "1e400"
    ]

    @Test(arguments: lexemes) func aNumberSurvivesSealingAndOpening(_ lexeme: String) throws {
        let vaultId = VaultID.random()
        let key = try VaultKey(bytes: SystemRandom().bytes(32), keyVersion: 1)
        let cipher = try ItemCipher(vaultId: Codec.vaultObjectId(vaultId), vaultKey: key)
        let (itemId, coreId) = (ItemID.random(), ItemID.random())
        let received = try cipher.seal(ItemPlaintext(json: Data(#"{"kind":"host","future":\#(lexeme)}"#.utf8)), itemId: Codec.itemId(itemId)).blob
        let document = try ItemCodec.open(received, itemId: itemId, keyVersion: 1, cipher: cipher)
        let saved = try ItemCodec.seal(document, itemId: coreId, cipher: cipher)
        let opened = try cipher.open(SealedItem(id: Codec.itemId(coreId), keyVersion: 1, blob: saved))
        #expect(opened.object["future"] == .number(lexeme))
    }

    /// "é" as one code point and as two: two keys in JSON, one Swift string.
    @Test func keysThatOnlyLookTheSameAreBothKept() throws {
        let cipher = try ItemCipher(vaultId: Codec.vaultObjectId(.random()), vaultKey: VaultKey(bytes: SystemRandom().bytes(32), keyVersion: 1))
        let (itemId, vaultId) = (ItemID.random(), VaultID.random())
        let (one, two) = ("caf\u{E9}", "cafe\u{301}")
        let marked = "\\u0000utf8:x"
        let json = #"{"kind":"host","address":"a.example.com","\#(two)":2,"\#(one)":1,"\#(marked)":3,"in":{"\#(one)":[{"\#(two)":4,"\#(one)":5}]}}"#
        let received = try cipher.seal(ItemPlaintext(json: Data(json.utf8)), itemId: Codec.itemId(itemId)).blob
        let document = try ItemCodec.open(received, itemId: itemId, keyVersion: 1, cipher: cipher)
        guard case var .host(host) = ItemDocument.decode(document, id: itemId, vaultID: vaultId) else {
            Issue.record("expected a host")
            return
        }
        host.label = "Edited"
        let saved = try ItemCodec.seal(ItemDocument.encode(.host(host)), itemId: itemId, cipher: cipher)
        let object = try cipher.open(SealedItem(id: Codec.itemId(itemId), keyVersion: 1, blob: saved)).object
        #expect(object["label"] == .string("Edited"))
        #expect(object[one] == .number("1") && object[two] == .number("2") && object["\u{0}utf8:x"] == .number("3"))
        let inner = object["in"]?.objectValue?[one]?.arrayValue?.first?.objectValue
        #expect(inner?[two] == .number("4") && inner?[one] == .number("5"))
        #expect(object.count == 7)
        #expect(throws: VaultCryptoError.self) { try ItemPlaintext(json: Data(#"{"kind":"host","\#(one)":1,"\#(one)":2}"#.utf8)) }
    }

    @Test func theSameValueIsNotAChange() {
        #expect(JSON.number(lexeme: "22") == .number(22))
        #expect(JSON.number(lexeme: "22.0") == .number(22))
        #expect(JSON.number(lexeme: "2.2e1") == .number(22))
        #expect(JSON.number(lexeme: "9007199254740993") != JSON.number(lexeme: "9007199254740992"))
    }
}
