import Foundation

/// Typed read views over ``ItemPlaintext`` for the known kinds of docs/E2E.md §8.2. A view only
/// exists when the required fields are present with the right types; optional fields with the
/// wrong type read as absent. Writes go through ``ItemPlaintext`` setters so the rest of the
/// object (unknown fields) is kept.
public struct HostView: Sendable, Equatable {
    public let address: String
    public let label: String?
    public let comment: String?
    /// 1–65535; out of range reads as absent.
    public let port: Int?
    public let username: String?
    public let password: String?
    public let keyId: ItemId?
    public let startupCommand: String?
    public let parentId: ItemId?
    public let tags: [String]?
    public let terminalTheme: String?
    public let jumpHostIds: [ItemId]?
    public let agentForwarding: Bool?
    public let env: [(name: String, value: String)]?

    public init?(_ item: ItemPlaintext) {
        guard item.kind == .host, let address = item.string("address") else { return nil }
        self.address = address
        label = item.string("label")
        comment = item.string("comment")
        port = item.int("port").flatMap(Self.validPort)
        username = item.string("username")
        password = item.string("password")
        keyId = item.itemId("keyId")
        startupCommand = item.string("startupCommand")
        parentId = item.itemId("parentId")
        tags = item.strings("tags")
        terminalTheme = item.string("terminalTheme")
        jumpHostIds = item.strings("jumpHostIds")?.compactMap { try? ItemId($0) }
        agentForwarding = item.bool("agentForwarding")
        env = item["env"]?.arrayValue?.compactMap { entry in
            guard let object = entry.objectValue, let name = object.present("name")?.stringValue,
                  let value = object.present("value")?.stringValue else { return nil }
            return (name, value)
        }
    }

    /// `label`, else `address`.
    public var displayName: String { label ?? address }

    static func validPort(_ port: Int) -> Int? { (1...65535).contains(port) ? port : nil }

    public static func == (lhs: HostView, rhs: HostView) -> Bool {
        lhs.address == rhs.address && lhs.label == rhs.label && lhs.comment == rhs.comment && lhs.port == rhs.port
            && lhs.username == rhs.username && lhs.password == rhs.password && lhs.keyId == rhs.keyId
            && lhs.startupCommand == rhs.startupCommand && lhs.parentId == rhs.parentId && lhs.tags == rhs.tags
            && lhs.terminalTheme == rhs.terminalTheme && lhs.jumpHostIds == rhs.jumpHostIds
            && lhs.agentForwarding == rhs.agentForwarding
            && lhs.env?.map(\.name) == rhs.env?.map(\.name) && lhs.env?.map(\.value) == rhs.env?.map(\.value)
    }
}

public struct GroupView: Sendable, Equatable {
    public let name: String
    public let parentId: ItemId?
    public let port: Int?
    public let username: String?
    public let password: String?
    public let keyId: ItemId?

    public init?(_ item: ItemPlaintext) {
        guard item.kind == .group, let name = item.string("name") else { return nil }
        self.name = name
        parentId = item.itemId("parentId")
        port = item.int("port").flatMap(HostView.validPort)
        username = item.string("username")
        password = item.string("password")
        keyId = item.itemId("keyId")
    }
}

public struct KeyView: Sendable, Equatable {
    public let label: String
    /// OpenSSH algorithm name; unknown names are kept as is.
    public let keyType: String
    public let privateKey: String
    public let publicKey: String
    public let passphrase: String?

    public init?(_ item: ItemPlaintext) {
        guard item.kind == .key, let label = item.string("label"), let keyType = item.string("keyType"),
              let privateKey = item.string("privateKey"), let publicKey = item.string("publicKey") else { return nil }
        self.label = label
        self.keyType = keyType
        self.privateKey = privateKey
        self.publicKey = publicKey
        passphrase = item.string("passphrase")
    }
}

public struct KnownHostView: Sendable, Equatable {
    public let hostPattern: String
    public let port: Int
    public let keyType: String
    /// Standard base64 key blob, as in `known_hosts`.
    public let publicKey: String
    /// RFC 3339 UTC.
    public let addedAt: String

    public init?(_ item: ItemPlaintext) {
        guard item.kind == .knownHost, let hostPattern = item.string("hostPattern"),
              let port = item.int("port").flatMap(HostView.validPort), let keyType = item.string("keyType"),
              let publicKey = item.string("publicKey"), let addedAt = item.string("addedAt") else { return nil }
        self.hostPattern = hostPattern
        self.port = port
        self.keyType = keyType
        self.publicKey = publicKey
        self.addedAt = addedAt
    }
}
