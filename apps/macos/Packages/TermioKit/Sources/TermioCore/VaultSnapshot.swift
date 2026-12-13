import Foundation

/// An immutable view of one vault's items, as the UI reads it.
public struct VaultSnapshot: Hashable, Sendable {
    public var vault: Vault
    public var hosts: [ItemID: Host]
    public var groups: [ItemID: HostGroup]
    public var keys: [ItemID: KeyItem]
    public var knownHosts: [ItemID: KnownHost]
    /// Items of kinds this client does not know; kept, never shown.
    public var unknown: [ItemID: [String: JSONValue]]
    /// Every tag of the vault. Tags outlive the last host that used them and are removed only
    /// from the tag filter. Sorted case-insensitively.
    public var tags: [String]

    public init(
        vault: Vault, hosts: [ItemID: Host] = [:], groups: [ItemID: HostGroup] = [:], keys: [ItemID: KeyItem] = [:],
        knownHosts: [ItemID: KnownHost] = [:], unknown: [ItemID: [String: JSONValue]] = [:], tags: [String] = []
    ) {
        self.vault = vault
        self.hosts = hosts
        self.groups = groups
        self.keys = keys
        self.knownHosts = knownHosts
        self.unknown = unknown
        self.tags = tags
    }

    public static func empty(_ vault: Vault) -> VaultSnapshot { VaultSnapshot(vault: vault) }

    public func item(_ id: ItemID) -> VaultItem? {
        if let host = hosts[id] { return .host(host) }
        if let group = groups[id] { return .group(group) }
        if let key = keys[id] { return .key(key) }
        if let knownHost = knownHosts[id] { return .knownHost(knownHost) }
        if let doc = unknown[id] { return .unknown(id: id, vaultID: vault.id, document: doc) }
        return nil
    }

    public func effectiveConfig(for host: Host) -> EffectiveConfig {
        ConfigResolver.resolve(host: host, groups: groups, keys: keys)
    }

    /// Ancestors of a group or host parent, root first (for breadcrumbs and `A › B` paths).
    public func path(to groupID: ItemID?) -> [HostGroup] {
        ConfigResolver.ancestors(of: groupID, vault: vault.id, groups: groups).reversed()
    }

    /// A group and every group below it (cycle-safe).
    public func subtree(of groupID: ItemID) -> Set<ItemID> {
        var result: Set<ItemID> = [groupID]
        var frontier = [groupID]
        while let current = frontier.popLast() {
            for group in groups.values where group.parentID == current && result.insert(group.id).inserted {
                frontier.append(group.id)
            }
        }
        return result
    }

    /// Hosts anywhere below the group (what the card subtitle counts).
    public func hostCount(in groupID: ItemID) -> Int {
        let tree = subtree(of: groupID)
        return hosts.values.count { host in host.parentID.map(tree.contains) ?? false }
    }

    /// True when moving `groupID` under `newParent` would create a cycle.
    public func wouldCreateCycle(group groupID: ItemID, newParent: ItemID?) -> Bool {
        guard let newParent else { return false }
        return subtree(of: groupID).contains(newParent)
    }
}
