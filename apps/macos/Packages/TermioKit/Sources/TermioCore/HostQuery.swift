import Foundation

/// Sort orders of the toolbar sort menu.
public enum ItemSort: String, CaseIterable, Sendable, Codable {
    case nameAscending
    case nameDescending
    case newest
    case oldest

    public var title: String {
        switch self {
        case .nameAscending: "A-z"
        case .nameDescending: "Z-a"
        case .newest: "Newest to oldest"
        case .oldest: "Oldest to newest"
        }
    }
}

/// What the hosts grid shows for one location, search and tag filter.
public struct HostListing: Equatable, Sendable {
    public var groups: [HostGroup]
    public var hosts: [Host]
    /// Root first, excluding the root itself; empty at the root.
    public var breadcrumb: [HostGroup]
}

/// Search, filter and sort rules for the hosts grid.
public enum HostQuery {
    /// Builds the grid content.
    /// - Root (`location == nil`): every host of the vault, flattened, and only top-level groups.
    /// - Inside a group: its direct sub-groups and its direct hosts.
    /// - While `search` is not blank: the Groups section is hidden and hosts match by label or
    ///   address (case- and diacritic-insensitive), within the current location's scope.
    public static func listing(
        _ snapshot: VaultSnapshot, location: ItemID?, search: String = "", tag: String? = nil, sort: ItemSort = .newest
    ) -> HostListing {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let scope: Set<ItemID>? = location.map { snapshot.subtree(of: $0) }
        var hosts = snapshot.hosts.values.filter { host in
            if !query.isEmpty {
                if let scope, !(host.parentID.map(scope.contains) ?? false) { return false }
                return matches(host, query: query)
            }
            guard let location else { return true }
            return host.parentID == location
        }
        if let tag { hosts = hosts.filter { $0.tags.contains(tag) } }
        let groups: [HostGroup] = query.isEmpty && tag == nil
            ? snapshot.groups.values.filter { location == nil ? isRoot($0, in: snapshot) : $0.parentID == location }
            : []
        return HostListing(
            groups: sorted(groups, by: sort, name: \.name),
            hosts: sorted(hosts, by: sort, name: \.displayName),
            breadcrumb: snapshot.path(to: location)
        )
    }

    public static func matches(_ host: Host, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return host.displayName.range(of: needle, options: options) != nil
            || host.address.range(of: needle, options: options) != nil
    }

    /// Hosts matching a palette / New-tab search (label, address, tags), best matches first.
    public static func search(_ hosts: some Sequence<Host>, query: String, limit: Int = 20) -> [Host] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let scored: [(Int, Host)] = hosts.compactMap { host in
            guard !needle.isEmpty else { return (3, host) }
            let name = host.displayName.lowercased()
            if name.hasPrefix(needle) { return (0, host) }
            if host.address.lowercased().hasPrefix(needle) { return (1, host) }
            if matches(host, query: needle) || host.tags.contains(where: { $0.lowercased().contains(needle) }) {
                return (2, host)
            }
            return nil
        }
        return scored
            .sorted { lhs, rhs in
                lhs.0 != rhs.0 ? lhs.0 < rhs.0 : lhs.1.displayName.localizedStandardCompare(rhs.1.displayName) == .orderedAscending
            }
            .prefix(limit)
            .map(\.1)
    }

    public static func sorted<T: Identifiable & Sendable>(
        _ items: [T], by sort: ItemSort, name: KeyPath<T, String>
    ) -> [T] where T.ID == ItemID {
        sorted(items, by: sort, name: name, created: nil)
    }

    public static func sorted(_ keys: [KeyItem], by sort: ItemSort) -> [KeyItem] {
        sorted(keys, by: sort, name: \.label, created: \.metadata.createdAt)
    }

    public static func sorted(_ knownHosts: [KnownHost], by sort: ItemSort) -> [KnownHost] {
        sorted(knownHosts, by: sort, name: \.displayName, created: \.addedAt)
    }

    private static func sorted<T: Identifiable>(
        _ items: [T], by sort: ItemSort, name: KeyPath<T, String>, created: KeyPath<T, Date>?
    ) -> [T] where T.ID == ItemID {
        func date(_ item: T) -> Date {
            if let created { return item[keyPath: created] }
            if let host = item as? Host { return host.metadata.createdAt }
            if let group = item as? HostGroup { return group.metadata.createdAt }
            return .distantPast
        }
        return items.sorted { lhs, rhs in
            let byName = lhs[keyPath: name].localizedStandardCompare(rhs[keyPath: name])
            switch sort {
            case .nameAscending where byName != .orderedSame: return byName == .orderedAscending
            case .nameDescending where byName != .orderedSame: return byName == .orderedDescending
            case .newest where date(lhs) != date(rhs): return date(lhs) > date(rhs)
            case .oldest where date(lhs) != date(rhs): return date(lhs) < date(rhs)
            default: return lhs.id < rhs.id
            }
        }
    }

    /// A group whose parent is missing (dangling reference) still shows at the root.
    private static func isRoot(_ group: HostGroup, in snapshot: VaultSnapshot) -> Bool {
        guard let parent = group.parentID else { return true }
        return snapshot.groups[parent] == nil
    }
}

extension HostQuery {
    /// Card subtitle: `ssh`, then the username or key label, then tags (`ssh, root, prod`).
    public static func subtitle(for host: Host, in snapshot: VaultSnapshot) -> String {
        let config = snapshot.effectiveConfig(for: host)
        var parts = ["ssh"]
        if let user = config.username {
            parts.append(user)
        } else if let keyID = config.keyID, let key = snapshot.keys[keyID] {
            parts.append(key.label)
        }
        parts.append(contentsOf: host.tags)
        return parts.joined(separator: ", ")
    }

    /// `N Host` / `N Hosts` for group cards.
    public static func hostCountText(_ count: Int) -> String { count == 1 ? "1 Host" : "\(count) Hosts" }
}
