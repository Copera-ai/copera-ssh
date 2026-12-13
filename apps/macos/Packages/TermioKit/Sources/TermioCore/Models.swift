import Foundation

/// A vault: the unit of encryption and sharing. Every item belongs to exactly one vault and its
/// references (`parentID`, `keyID`) never point outside it (`docs/E2E.md` §8.2, §10).
public struct Vault: Identifiable, Hashable, Sendable, Codable {
    public enum Kind: String, Sendable, Codable {
        case personal
        case shared

        /// Lenient: an unknown server value reads as `shared` (the safer assumption for UI copy).
        public init(from decoder: any Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Kind(rawValue: raw) ?? .shared
        }
    }

    public var id: VaultID
    public var name: String
    public var kind: Kind

    public init(id: VaultID, name: String, kind: Kind) {
        self.id = id
        self.name = name
        self.kind = kind
    }
}

/// Local bookkeeping that is not part of the item JSON (the server stamps its own timestamps).
public struct ItemMetadata: Hashable, Sendable {
    public var createdAt: Date
    public var updatedAt: Date

    public init(createdAt: Date = Date(), updatedAt: Date? = nil) {
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }
}

/// An SSH host (`kind: "host"`).
public struct Host: Identifiable, Hashable, Sendable {
    public var id: ItemID
    public var vaultID: VaultID
    public var address: String
    public var label: String?
    public var comment: String?
    public var port: Int?
    public var username: String?
    public var password: String?
    public var keyID: ItemID?
    public var startupCommand: String?
    public var parentID: ItemID?
    public var tags: [String]
    public var terminalTheme: String?
    public var metadata: ItemMetadata
    /// Fields this client does not model (including the reserved `jumpHostIds`, `agentForwarding`, `env`).
    public var extras: [String: JSONValue]

    public init(
        id: ItemID = .random(), vaultID: VaultID, address: String, label: String? = nil, comment: String? = nil,
        port: Int? = nil, username: String? = nil, password: String? = nil, keyID: ItemID? = nil,
        startupCommand: String? = nil, parentID: ItemID? = nil, tags: [String] = [], terminalTheme: String? = nil,
        metadata: ItemMetadata = ItemMetadata(), extras: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.vaultID = vaultID
        self.address = address
        self.label = label
        self.comment = comment
        self.port = port
        self.username = username
        self.password = password
        self.keyID = keyID
        self.startupCommand = startupCommand
        self.parentID = parentID
        self.tags = tags
        self.terminalTheme = terminalTheme
        self.metadata = metadata
        self.extras = extras
    }

    /// Card title: the label, or the address when the label is empty.
    public var displayName: String { label.nonBlank ?? address }
}

/// A folder of hosts (`kind: "group"`). Its SSH defaults are inherited by every descendant;
/// the nearest group that sets a field wins (`ConfigResolver`).
public struct HostGroup: Identifiable, Hashable, Sendable {
    public var id: ItemID
    public var vaultID: VaultID
    public var name: String
    public var parentID: ItemID?
    public var port: Int?
    public var username: String?
    public var password: String?
    public var keyID: ItemID?
    public var metadata: ItemMetadata
    public var extras: [String: JSONValue]

    public init(
        id: ItemID = .random(), vaultID: VaultID, name: String, parentID: ItemID? = nil, port: Int? = nil,
        username: String? = nil, password: String? = nil, keyID: ItemID? = nil,
        metadata: ItemMetadata = ItemMetadata(), extras: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.vaultID = vaultID
        self.name = name
        self.parentID = parentID
        self.port = port
        self.username = username
        self.password = password
        self.keyID = keyID
        self.metadata = metadata
        self.extras = extras
    }

    /// True when the group sets any SSH default (the "SSH defaults" section is shown).
    public var hasSSHDefaults: Bool {
        port != nil || username.nonBlank != nil || password.nonBlank != nil || keyID != nil
    }
}

/// A private key stored in the vault (`kind: "key"`). Plaintext lives in memory only.
public struct KeyItem: Identifiable, Hashable, Sendable {
    public var id: ItemID
    public var vaultID: VaultID
    public var label: String
    /// OpenSSH algorithm name (`ssh-ed25519`, `ecdsa-sha2-nistp256`, `ssh-rsa`, …).
    public var keyType: String
    public var privateKey: String
    public var publicKey: String
    public var passphrase: String?
    public var metadata: ItemMetadata
    public var extras: [String: JSONValue]

    public init(
        id: ItemID = .random(), vaultID: VaultID, label: String, keyType: String, privateKey: String = "",
        publicKey: String = "", passphrase: String? = nil, metadata: ItemMetadata = ItemMetadata(),
        extras: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.vaultID = vaultID
        self.label = label
        self.keyType = keyType
        self.privateKey = privateKey
        self.publicKey = publicKey
        self.passphrase = passphrase
        self.metadata = metadata
        self.extras = extras
    }

    /// Short type for card subtitles: `ED25519`, `ECDSA`, `RSA`, or the raw name.
    public var typeDisplayName: String {
        switch keyType {
        case "ssh-ed25519": "ED25519"
        case let type where type.hasPrefix("ecdsa-"): "ECDSA"
        case "ssh-rsa", "rsa-sha2-256", "rsa-sha2-512": "RSA"
        default: keyType.uppercased()
        }
    }
}

/// A trusted host key (`kind: "knownHost"`).
public struct KnownHost: Identifiable, Hashable, Sendable {
    public var id: ItemID
    public var vaultID: VaultID
    public var hostPattern: String
    public var port: Int
    public var keyType: String
    public var publicKey: String
    public var addedAt: Date
    public var metadata: ItemMetadata
    public var extras: [String: JSONValue]

    public init(
        id: ItemID = .random(), vaultID: VaultID, hostPattern: String, port: Int = 22, keyType: String,
        publicKey: String, addedAt: Date = Date(), metadata: ItemMetadata = ItemMetadata(),
        extras: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.vaultID = vaultID
        self.hostPattern = hostPattern
        self.port = port
        self.keyType = keyType
        self.publicKey = publicKey
        self.addedAt = addedAt
        self.metadata = metadata
        self.extras = extras
    }

    /// `host`, or `[host]:port` when the port is not 22 (the `known_hosts` notation).
    public var displayName: String { port == 22 ? hostPattern : "[\(hostPattern)]:\(port)" }
}

/// One vault item of any kind. `unknown` keeps an item of a kind this client does not know:
/// it is stored and re-sealed untouched, never shown.
public enum VaultItem: Hashable, Sendable {
    case host(Host)
    case group(HostGroup)
    case key(KeyItem)
    case knownHost(KnownHost)
    case unknown(id: ItemID, vaultID: VaultID, document: [String: JSONValue])

    public var id: ItemID {
        switch self {
        case let .host(item): item.id
        case let .group(item): item.id
        case let .key(item): item.id
        case let .knownHost(item): item.id
        case let .unknown(id, _, _): id
        }
    }

    public var vaultID: VaultID {
        switch self {
        case let .host(item): item.vaultID
        case let .group(item): item.vaultID
        case let .key(item): item.vaultID
        case let .knownHost(item): item.vaultID
        case let .unknown(_, vaultID, _): vaultID
        }
    }
}

extension String? {
    /// The string with surrounding whitespace removed, or nil when that leaves nothing.
    public var nonBlank: String? {
        guard let trimmed = self?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
