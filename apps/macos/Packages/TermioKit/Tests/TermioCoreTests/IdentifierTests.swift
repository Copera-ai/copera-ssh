import Foundation
@testable import TermioCore
import Testing

struct ItemIDTests {
    @Test func randomIsTwentyTwoCanonicalCharacters() throws {
        for _ in 0..<50 {
            let id = ItemID.random()
            #expect(id.string.count == 22)
            #expect(id.bytes.count == ItemID.byteCount)
            let parsed = try #require(ItemID(string: id.string))
            #expect(parsed == id)
        }
    }

    @Test func randomIdsDiffer() {
        let ids = Set((0..<100).map { _ in ItemID.random() })
        #expect(ids.count == 100)
    }

    @Test func bytesRoundTripUsesURLSafeAlphabet() throws {
        let id = try #require(ItemID(bytes: [UInt8](repeating: 0xFF, count: 16)))
        #expect(id.string == String(repeating: "_", count: 21) + "w")
        #expect(id.description == id.string)
        let parsed = try #require(ItemID(string: id.string))
        #expect(parsed.bytes == id.bytes)

        let mixed = try #require(ItemID(bytes: [0xFB, 0xFF] + [UInt8](repeating: 0, count: 14)))
        #expect(mixed.string.hasPrefix("-_8"))
        #expect(!mixed.string.contains("+") && !mixed.string.contains("/") && !mixed.string.contains("="))
    }

    @Test func zeroIDParses() throws {
        let id = try #require(ItemID(string: String(repeating: "A", count: 22)))
        #expect(id.bytes == [UInt8](repeating: 0, count: 16))
    }

    @Test func rejectsWrongByteCount() {
        #expect(ItemID(bytes: [UInt8](repeating: 1, count: 15)) == nil)
        #expect(ItemID(bytes: [UInt8](repeating: 1, count: 17)) == nil)
    }

    @Test(arguments: [
        String(repeating: "A", count: 21),
        String(repeating: "A", count: 23),
        "",
        String(repeating: "A", count: 21) + "B", // non-canonical trailing bits
        String(repeating: "A", count: 21) + "x", // non-canonical trailing bits
        String(repeating: "A", count: 20) + "+A", // standard base64 alphabet
        String(repeating: "A", count: 20) + "/A",
        String(repeating: "A", count: 20) + "==",
        String(repeating: "A", count: 21) + "é", // non-ASCII
        String(repeating: "A", count: 21) + " ",
    ])
    func rejectsMalformedStrings(_ text: String) {
        #expect(ItemID(string: text) == nil)
    }

    @Test func comparableIsLexicographicOnBytes() throws {
        let low = try #require(ItemID(bytes: [0] + [UInt8](repeating: 0xFF, count: 15)))
        let high = try #require(ItemID(bytes: [1] + [UInt8](repeating: 0, count: 15)))
        #expect(low < high)
        #expect(!(high < low))
    }

    @Test func codableUsesStringForm() throws {
        let id = ItemID.random()
        let data = try JSONEncoder().encode([id])
        #expect(String(bytes: data, encoding: .utf8) == "[\"\(id.string)\"]")
        #expect(try JSONDecoder().decode([ItemID].self, from: data) == [id])
    }

    @Test func decodingMalformedIDThrows() {
        let data = Data("[\"not-an-item-id\"]".utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([ItemID].self, from: data) }
    }
}

struct VaultIDTests {
    @Test func randomIsTwentyFourLowercaseHex() {
        let id = VaultID.random()
        #expect(id.rawValue.count == 24)
        #expect(id.rawValue.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        #expect(id.description == id.rawValue)
    }

    @Test func uppercaseIsNormalised() throws {
        let id = try #require(VaultID("ABCDEF0123456789ABCDEF01"))
        #expect(id.rawValue == "abcdef0123456789abcdef01")
        #expect(id == VaultID("abcdef0123456789abcdef01"))
    }

    @Test(arguments: [
        "", "abcdef0123456789abcdef0", "abcdef0123456789abcdef012", "abcdef0123456789abcdef0g",
        "abcdef0123456789abcdef 1",
    ])
    func rejectsMalformed(_ text: String) {
        #expect(VaultID(text) == nil)
    }

    @Test func codableRoundTripAndRejectsMalformed() throws {
        let id = VaultID.random()
        let data = try JSONEncoder().encode([id])
        #expect(try JSONDecoder().decode([VaultID].self, from: data) == [id])
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode([VaultID].self, from: Data("[\"xyz\"]".utf8))
        }
    }
}

struct VaultKindTests {
    @Test func unknownKindDecodesAsShared() throws {
        let data = Data("[\"personal\",\"shared\",\"team-v2\"]".utf8)
        let kinds = try JSONDecoder().decode([Vault.Kind].self, from: data)
        #expect(kinds == [.personal, .shared, .shared])
    }
}
