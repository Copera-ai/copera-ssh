import CryptoKit
import Foundation

/// `padded = u32be(len(json)) ‖ json ‖ 0x00 × p`, `(4 + len + p) mod 64 = 0` (docs/E2E.md §8.3).
public enum ItemPadding {
    public static let block = 64
    public static let maxPaddedLength = 65_536
    public static let maxContentLength = maxPaddedLength - 4

    /// `padding` when the content exceeds 65,532 bytes (E2E.md §2, "which code wins").
    public static func pad(_ content: Data) throws -> Data {
        guard content.count <= maxContentLength else { throw VaultCryptoError.padding }
        let unpadded = 4 + content.count
        let total = (unpadded + block - 1) / block * block
        var out = Primitives.u32be(UInt32(content.count))
        out.append(content)
        out.append(Data(count: total - unpadded))
        return out
    }

    /// Checks length, block multiple, maximum and that every padding byte is zero (`padding`).
    public static func unpad(_ padded: Data) throws -> Data {
        let bytes = [UInt8](padded)
        guard bytes.count >= 4, bytes.count.isMultiple(of: block), bytes.count <= maxPaddedLength else {
            throw VaultCryptoError.padding
        }
        let length = Int(bytes[0]) << 24 | Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
        guard length <= bytes.count - 4 else { throw VaultCryptoError.padding }
        var nonZero: UInt8 = 0
        for byte in bytes[(4 + length)...] { nonZero |= byte }
        guard nonZero == 0 else { throw VaultCryptoError.padding }
        return Data(bytes[4..<(4 + length)])
    }
}

/// Seals and opens items of one vault at one `keyVersion` (§8.4):
/// `blob = seal(itemKey, "item", vaultId ‖ itemId, padded)`.
public struct ItemCipher: Sendable {
    public let vaultId: ObjectId
    public let vaultKey: VaultKey

    public init(vaultId: ObjectId, vaultKey: VaultKey) {
        self.vaultId = vaultId
        self.vaultKey = vaultKey
    }

    public var keyVersion: Int { vaultKey.keyVersion }

    func context(_ itemId: ItemId) -> Data { vaultId.bytes + itemId.bytes }

    /// Encodes, pads and seals an item. The envelope stores `keyVersion` next to the blob.
    public func seal(_ item: ItemPlaintext, itemId: ItemId) throws -> SealedItem {
        try sealPadded(ItemPadding.pad(item.encoded()), itemId: itemId)
    }

    /// Seals already padded bytes (rotation). The padding is validated first.
    public func sealPadded(_ padded: Data, itemId: ItemId) throws -> SealedItem {
        try sealPadded(padded, itemId: itemId, nonce: AES.GCM.Nonce())
    }

    func sealPadded(_ padded: Data, itemId: ItemId, nonce: AES.GCM.Nonce) throws -> SealedItem {
        _ = try ItemPadding.unpad(padded)
        return try sealBytes(padded, itemId: itemId, nonce: nonce)
    }

    /// Not checked in any way: only a rotation, which carries what other clients wrote, may use it.
    func sealBytes(_ bytes: Data, itemId: ItemId, nonce: AES.GCM.Nonce = AES.GCM.Nonce()) throws -> SealedItem {
        let blob = try Seal.seal(bytes, key: vaultKey.itemKey, label: .item, context: context(itemId), nonce: nonce)
        return SealedItem(id: itemId, keyVersion: keyVersion, blob: blob)
    }

    /// Opens to the raw padded bytes (validated). `authentication` for another key, vault or
    /// item id; `invalidInput` if the envelope's `keyVersion` is not this cipher's.
    public func openPadded(_ item: SealedItem) throws -> SecretBytes {
        let padded = try openBytes(item)
        _ = try ItemPadding.unpad(padded.data)
        return padded
    }

    /// What was sealed, whatever it says: the same as ``openPadded(_:)`` without its check of the
    /// padding. To compare versions and to seal them again, never to read them.
    public func openBytes(_ item: SealedItem) throws -> SecretBytes {
        guard item.keyVersion == keyVersion else { throw VaultCryptoError.invalidInput("item keyVersion does not match the vault key") }
        return try SecretBytes(Seal.open(item.blob, key: vaultKey.itemKey, label: .item, context: context(item.id)))
    }

    /// Opens and parses an item. Unknown kinds are returned, not rejected (§8.2).
    public func open(_ item: SealedItem) throws -> ItemPlaintext {
        let padded = try openPadded(item)
        return try ItemPlaintext(json: ItemPadding.unpad(padded.data))
    }
}

/// An item blob with the metadata the envelope carries next to it (§12.5).
public struct SealedItem: Sendable, Equatable {
    public var id: ItemId
    public var keyVersion: Int
    public var blob: Data

    public init(id: ItemId, keyVersion: Int, blob: Data) {
        self.id = id
        self.keyVersion = keyVersion
        self.blob = blob
    }
}

/// Item kinds of §8.2. Unknown values are kept as `.unknown` and passed through untouched.
public enum ItemKind: Sendable, Hashable {
    case host
    case group
    case key
    case knownHost
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "host": self = .host
        case "group": self = .group
        case "key": self = .key
        case "knownHost": self = .knownHost
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .host: "host"
        case .group: "group"
        case .key: "key"
        case .knownHost: "knownHost"
        case let .unknown(value): value
        }
    }
}

/// Neutral item plaintext: the whole JSON object (unknown fields included) plus its kind.
/// `TermioCore` builds its domain models from this; edits overwrite fields and re-encode the
/// whole object so fields this client does not know survive.
public struct ItemPlaintext: Sendable, Equatable {
    public var object: JSONObject

    /// `kind` must be a string; everything else is preserved as is.
    public init(object: JSONObject) throws {
        guard object.present("kind")?.stringValue != nil else { throw VaultCryptoError.invalidInput("item has no kind") }
        self.object = object
    }

    /// Parses item JSON. Top level must be an object with a string `kind`.
    public init(json: Data) throws {
        guard case let .object(object) = try JSONValue.parse(json) else {
            throw VaultCryptoError.invalidInput("item JSON is not an object")
        }
        try self.init(object: object)
    }

    public var kind: ItemKind {
        ItemKind(rawValue: object.present("kind")?.stringValue ?? "")
    }

    /// Compact UTF-8 JSON in the object's key order.
    public func encoded() -> Data {
        JSONValue.object(object).encoded()
    }

    /// Field access with `null` read as absent. Setting `nil` removes the field (writers omit
    /// unset fields).
    public subscript(field: String) -> JSONValue? {
        get { object.present(field) }
        set { object[field] = newValue }
    }

    public func string(_ field: String) -> String? { self[field]?.stringValue }
    public func int(_ field: String) -> Int? { self[field]?.intValue }
    public func bool(_ field: String) -> Bool? { self[field]?.boolValue }

    /// A reference field (`parentId`, `keyId`) as an item id; malformed → nil.
    public func itemId(_ field: String) -> ItemId? {
        string(field).flatMap { try? ItemId($0) }
    }

    public func strings(_ field: String) -> [String]? {
        self[field]?.arrayValue?.compactMap(\.stringValue)
    }

    public mutating func set(_ field: String, string value: String?) { self[field] = value.map(JSONValue.string) }
    public mutating func set(_ field: String, int value: Int?) { self[field] = value.map(JSONValue.int) }
    public mutating func set(_ field: String, bool value: Bool?) { self[field] = value.map(JSONValue.bool) }
    public mutating func set(_ field: String, itemId value: ItemId?) { self[field] = value.map { .string($0.string) } }
    public mutating func set(_ field: String, strings value: [String]?) { self[field] = value.map { .array($0.map(JSONValue.string)) } }
}
