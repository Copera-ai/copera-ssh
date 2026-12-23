import Foundation
import TermioCore
import struct VaultCrypto.JSONObject
import enum VaultCrypto.JSONValue

/// Between the item documents of `TermioCore` and the JSON that `VaultCrypto` seals. Numbers go
/// over as lexemes, so one this app does not understand keeps every digit (`docs/E2E-vaults.md` §8.2).
enum ItemJSON {
    static func object(_ document: ItemCodec.Document) -> JSONObject {
        JSONObject(document.sorted { $0.key < $1.key }.map { (jsonKey($0.key), encode($0.value)) })
    }

    static func document(_ object: JSONObject) -> ItemCodec.Document {
        Dictionary(uniqueKeysWithValues: object.map { (documentKey($0.key), decode($0.value)) })
    }

    // Two JSON keys may be one Swift string, "é" as one code point and as two. The document of an item
    // is a dictionary, so it holds any key that is not ASCII by its bytes: both are there, and both are
    // written back. No field this app knows has such a key.
    private static let marker = "\u{0}utf8:"

    private static func documentKey(_ key: String) -> String {
        let bytes = key.utf8
        guard !bytes.allSatisfy({ $0 < 0x80 }) || key.hasPrefix(marker) else { return key }
        return marker + Data(bytes).base64EncodedString()
    }

    private static func jsonKey(_ key: String) -> String {
        guard key.hasPrefix(marker), let bytes = Data(base64Encoded: String(key.dropFirst(marker.count))) else { return key }
        return String(data: bytes, encoding: .utf8) ?? key
    }

    private static func encode(_ value: TermioCore.JSONValue) -> JSONValue {
        switch value {
        case .null: .null
        case let .bool(value): .bool(value)
        case .number, .exactNumber: .number(value.numberLexeme ?? "0")
        case let .string(value): .string(value)
        case let .array(values): .array(values.map(encode))
        case let .object(fields): .object(object(fields))
        }
    }

    private static func decode(_ value: JSONValue) -> TermioCore.JSONValue {
        switch value {
        case .null: .null
        case let .bool(value): .bool(value)
        case let .number(lexeme): .number(lexeme: lexeme)
        case let .string(value): .string(value)
        case let .array(values): .array(values.map(decode))
        case let .object(object): .object(document(object))
        }
    }
}
