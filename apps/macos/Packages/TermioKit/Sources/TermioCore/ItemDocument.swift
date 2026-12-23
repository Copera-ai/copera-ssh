import Foundation

/// Maps models to and from the item plaintext JSON of `docs/E2E.md` §8.2. Known fields become
/// typed properties; everything else stays in `extras` and is written back unchanged. Absent and
/// `null` both mean "not set"; writers omit unset fields. Phase 7 seals these documents.
public enum ItemDocument {
    public static func encode(_ item: VaultItem) -> [String: JSONValue] {
        switch item {
        case let .host(host): encode(host)
        case let .group(group): encode(group)
        case let .key(key): encode(key)
        case let .knownHost(knownHost): encode(knownHost)
        case let .unknown(_, _, document): document
        }
    }

    /// Decodes one document. Unknown kinds and malformed known kinds come back as `.unknown`, so
    /// nothing is ever dropped.
    public static func decode(_ document: [String: JSONValue], id: ItemID, vaultID: VaultID) -> VaultItem {
        var fields = document
        let kind = fields.removeValue(forKey: "kind")?.stringValue
        let item: VaultItem? = switch kind {
        case "host": decodeHost(&fields, id: id, vaultID: vaultID).map(VaultItem.host)
        case "group": decodeGroup(&fields, id: id, vaultID: vaultID).map(VaultItem.group)
        case "key": decodeKey(&fields, id: id, vaultID: vaultID).map(VaultItem.key)
        case "knownHost": decodeKnownHost(&fields, id: id, vaultID: vaultID).map(VaultItem.knownHost)
        default: nil
        }
        return item ?? .unknown(id: id, vaultID: vaultID, document: document)
    }

    // MARK: Encoding

    private static func encode(_ host: Host) -> [String: JSONValue] {
        var doc = host.extras
        doc["kind"] = .string("host")
        doc["address"] = .string(host.address)
        doc.set("label", host.label.nonBlank)
        doc.set("comment", host.comment.nonBlank)
        doc.set("port", host.port)
        doc.set("username", host.username.nonBlank)
        doc.set("password", host.password.flatMap { $0.isEmpty ? nil : $0 })
        doc.set("keyId", host.keyID?.string)
        doc.set("startupCommand", host.startupCommand.nonBlank)
        doc.set("parentId", host.parentID?.string)
        if !host.tags.isEmpty { doc["tags"] = .array(host.tags.map(JSONValue.string)) }
        doc.set("terminalTheme", host.terminalTheme)
        return doc
    }

    private static func encode(_ group: HostGroup) -> [String: JSONValue] {
        var doc = group.extras
        doc["kind"] = .string("group")
        doc["name"] = .string(group.name)
        doc.set("parentId", group.parentID?.string)
        doc.set("port", group.port)
        doc.set("username", group.username.nonBlank)
        doc.set("password", group.password.flatMap { $0.isEmpty ? nil : $0 })
        doc.set("keyId", group.keyID?.string)
        return doc
    }

    private static func encode(_ key: KeyItem) -> [String: JSONValue] {
        var doc = key.extras
        doc["kind"] = .string("key")
        doc["label"] = .string(key.label)
        doc["keyType"] = .string(key.keyType)
        doc["privateKey"] = .string(key.privateKey)
        doc["publicKey"] = .string(key.publicKey)
        doc.set("passphrase", key.passphrase.flatMap { $0.isEmpty ? nil : $0 })
        return doc
    }

    private static func encode(_ knownHost: KnownHost) -> [String: JSONValue] {
        var doc = knownHost.extras
        doc["kind"] = .string("knownHost")
        doc["hostPattern"] = .string(knownHost.hostPattern)
        doc["port"] = .number(Double(knownHost.port))
        doc["keyType"] = .string(knownHost.keyType)
        doc["publicKey"] = .string(knownHost.publicKey)
        doc["addedAt"] = .string(rfc3339.string(from: knownHost.addedAt))
        return doc
    }

    // MARK: Decoding

    private static func decodeHost(_ fields: inout [String: JSONValue], id: ItemID, vaultID: VaultID) -> Host? {
        guard let address = fields.string("address") else { return nil }
        return Host(
            id: id, vaultID: vaultID, address: address,
            label: fields.string("label"),
            comment: fields.string("comment"),
            port: fields.port(),
            username: fields.string("username"),
            password: fields.string("password"),
            keyID: fields.id("keyId"),
            startupCommand: fields.string("startupCommand"),
            parentID: fields.id("parentId"),
            tags: fields.strings("tags") ?? [],
            terminalTheme: fields.string("terminalTheme"),
            extras: fields
        )
    }

    private static func decodeGroup(_ fields: inout [String: JSONValue], id: ItemID, vaultID: VaultID) -> HostGroup? {
        guard let name = fields.string("name") else { return nil }
        return HostGroup(
            id: id, vaultID: vaultID, name: name,
            parentID: fields.id("parentId"),
            port: fields.port(),
            username: fields.string("username"),
            password: fields.string("password"),
            keyID: fields.id("keyId"),
            extras: fields
        )
    }

    private static func decodeKey(_ fields: inout [String: JSONValue], id: ItemID, vaultID: VaultID) -> KeyItem? {
        guard let label = fields.string("label"), let keyType = fields.string("keyType") else {
            return nil
        }
        return KeyItem(
            id: id, vaultID: vaultID, label: label, keyType: keyType,
            privateKey: fields.string("privateKey") ?? "",
            publicKey: fields.string("publicKey") ?? "",
            passphrase: fields.string("passphrase"),
            extras: fields
        )
    }

    private static func decodeKnownHost(_ fields: inout [String: JSONValue], id: ItemID, vaultID: VaultID) -> KnownHost? {
        guard let pattern = fields.string("hostPattern"),
              let keyType = fields.string("keyType"),
              let publicKey = fields.string("publicKey")
        else { return nil }
        let port = fields.port() ?? 22
        let addedAt = fields.string("addedAt").flatMap(parseDate) ?? Date(timeIntervalSince1970: 0)
        return KnownHost(
            id: id, vaultID: vaultID, hostPattern: pattern, port: port, keyType: keyType, publicKey: publicKey,
            addedAt: addedAt, extras: fields
        )
    }

    /// RFC 3339 with or without fractional seconds.
    private static func parseDate(_ text: String) -> Date? {
        rfc3339.date(from: text) ?? rfc3339Fractional.date(from: text)
    }

    nonisolated(unsafe) private static let rfc3339Fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    nonisolated(unsafe) private static let rfc3339: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}

private extension [String: JSONValue] {
    /// Removes and returns a known field only when it has the expected shape; `null` reads as
    /// absent and is dropped. A field of the wrong type stays in the map, so it lands in `extras`
    /// and is written back unchanged (`docs/E2E.md` §8.2).
    mutating func take(_ key: String, where valid: (JSONValue) -> Bool) -> JSONValue? {
        guard let value = self[key] else { return nil }
        if case .null = value {
            removeValue(forKey: key)
            return nil
        }
        guard valid(value) else { return nil }
        return removeValue(forKey: key)
    }

    mutating func string(_ key: String) -> String? { take(key) { $0.stringValue != nil }?.stringValue }

    /// 1 to 65535; anything else reads as not set and stays as it is.
    mutating func port() -> Int? { take("port") { $0.intValue.map((1...65_535).contains) ?? false }?.intValue }

    mutating func id(_ key: String) -> ItemID? {
        take(key) { $0.stringValue.flatMap(ItemID.init(string:)) != nil }?.stringValue.flatMap(ItemID.init(string:))
    }

    mutating func strings(_ key: String) -> [String]? {
        take(key) { $0.arrayValue?.allSatisfy { $0.stringValue != nil } ?? false }?.arrayValue?.compactMap(\.stringValue)
    }

    /// Writes a known field when set. When unset, leaves whatever `extras` holds under that key
    /// (only a malformed value can be there, and it must survive).
    mutating func set(_ key: String, _ value: String?) {
        if let value { self[key] = .string(value) }
    }

    mutating func set(_ key: String, _ value: Int?) {
        if let value { self[key] = .number(Double(value)) }
    }
}
