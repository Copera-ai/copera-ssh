import Foundation

/// Where an effective value came from.
public enum ConfigSource: Hashable, Sendable {
    case host
    case group(ItemID)
    case defaultValue
    case unset
}

/// The connection settings a host actually uses after inheritance.
public struct EffectiveConfig: Hashable, Sendable {
    public var port: Int
    public var username: String?
    public var password: String?
    public var keyID: ItemID?
    public var portSource: ConfigSource
    public var usernameSource: ConfigSource
    public var passwordSource: ConfigSource
    public var keySource: ConfigSource

    public static let defaultPort = 22
}

/// Resolves port, username, password and key through nested groups: the host's own value wins,
/// then the nearest ancestor group that sets the field, then the default (port 22, others unset).
/// Cycle-safe: a group seen twice stops the walk. A `keyID` that does not resolve to a key in the
/// same vault is treated as unset and the walk continues (`docs/E2E.md` §10).
public enum ConfigResolver {
    public static func resolve(
        host: Host, groups: [ItemID: HostGroup], keys: [ItemID: KeyItem]
    ) -> EffectiveConfig {
        var config = EffectiveConfig(
            port: EffectiveConfig.defaultPort, username: nil, password: nil, keyID: nil,
            portSource: .defaultValue, usernameSource: .unset, passwordSource: .unset, keySource: .unset
        )
        var portSet = false, userSet = false, passwordSet = false, keySet = false
        func validKey(_ id: ItemID?, vault: VaultID) -> ItemID? {
            guard let id, let key = keys[id], key.vaultID == vault else { return nil }
            return id
        }

        if let port = host.port { config.port = port; config.portSource = .host; portSet = true }
        if let user = host.username.nonBlank { config.username = user; config.usernameSource = .host; userSet = true }
        if let password = host.password, !password.isEmpty {
            config.password = password; config.passwordSource = .host; passwordSet = true
        }
        if let key = validKey(host.keyID, vault: host.vaultID) { config.keyID = key; config.keySource = .host; keySet = true }

        for group in ancestors(of: host.parentID, vault: host.vaultID, groups: groups) {
            if !portSet, let port = group.port { config.port = port; config.portSource = .group(group.id); portSet = true }
            if !userSet, let user = group.username.nonBlank {
                config.username = user; config.usernameSource = .group(group.id); userSet = true
            }
            if !passwordSet, let password = group.password, !password.isEmpty {
                config.password = password; config.passwordSource = .group(group.id); passwordSet = true
            }
            if !keySet, let key = validKey(group.keyID, vault: host.vaultID) {
                config.keyID = key; config.keySource = .group(group.id); keySet = true
            }
            if portSet, userSet, passwordSet, keySet { break }
        }
        return config
    }

    /// The chain of groups from `start` up to the root, nearest first. Stops at a missing group,
    /// a group of another vault, or a cycle.
    public static func ancestors(of start: ItemID?, vault: VaultID, groups: [ItemID: HostGroup]) -> [HostGroup] {
        var chain: [HostGroup] = []
        var seen: Set<ItemID> = []
        var cursor = start
        while let id = cursor, let group = groups[id], group.vaultID == vault, seen.insert(id).inserted {
            chain.append(group)
            cursor = group.parentID
        }
        return chain
    }
}
