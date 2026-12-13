import Foundation

extension InMemoryVaultRepository {
    public func transfer(_ request: TransferRequest) throws -> [ItemID: ItemID] {
        let (ids, source, destination, mode) = (request.ids, request.source, request.destination, request.mode)
        let destinationParent = request.destinationParent
        let policy = request.keys
        let sourceSnapshot = try snapshot(of: source)
        var target = try snapshot(of: destination)
        if source == destination, mode == .move { return [:] }
        if let destinationParent, target.groups[destinationParent] == nil {
            throw VaultRepositoryError.invalidReference(destinationParent)
        }
        var plan = VaultTransferPlan(source: sourceSnapshot, sameVault: source == destination, policy: policy)
        let items = try plan.expand(ids)
        let written = plan.rewrite(items, into: destination, parent: destinationParent)
        for item in written { Self.put(item, into: &target) }
        stores[destination] = target
        notify(destination)

        if mode == .move {
            var remaining = sourceSnapshot
            let groups = items.compactMap { item -> ItemID? in
                if case let .group(group) = item { return group.id }
                return nil
            }
            let others = items.map(\.id).filter { !groups.contains($0) }
            Self.remove(others, from: &remaining)
            Self.remove(groups, from: &remaining)
            stores[source] = remaining
            notify(source)
        }
        return plan.idMap
    }
}

/// The id rewriting of a cross-vault copy (`docs/E2E.md` §10), kept pure for testing.
package struct VaultTransferPlan {
    let source: VaultSnapshot
    let sameVault: Bool
    let policy: KeyReferencePolicy
    /// Old id → new id for every item written (transferred items and copied keys).
    package private(set) var idMap: [ItemID: ItemID] = [:]
    private var copiedKeys: [KeyItem] = []

    package init(source: VaultSnapshot, sameVault: Bool, policy: KeyReferencePolicy) {
        self.source = source
        self.sameVault = sameVault
        self.policy = policy
    }

    /// The items to write: groups carry their subtree and the hosts inside it.
    package mutating func expand(_ ids: [ItemID]) throws -> [VaultItem] {
        var seen: Set<ItemID> = []
        var result: [VaultItem] = []
        func add(_ item: VaultItem) {
            if seen.insert(item.id).inserted { result.append(item) }
        }
        for id in ids {
            guard let item = source.item(id) else { throw VaultRepositoryError.itemNotFound(id) }
            if case .group = item {
                let tree = source.subtree(of: id)
                // Parents before children, so the rewrite sees mapped parents.
                for groupID in tree.sorted(by: { depth($0) < depth($1) }) {
                    if let group = source.groups[groupID] { add(.group(group)) }
                }
                for host in source.hosts.values.sorted(by: { $0.id < $1.id }) where host.parentID.map(tree.contains) ?? false {
                    add(.host(host))
                }
            } else {
                add(item)
            }
        }
        for item in result { idMap[item.id] = .random() }
        return result
    }

    package mutating func rewrite(_ items: [VaultItem], into vault: VaultID, parent: ItemID?) -> [VaultItem] {
        let moving = Set(items.map(\.id))
        var output: [VaultItem] = items.map { item in
            // swiftlint:disable:next force_unwrapping
            let newID = idMap[item.id]!
            switch item {
            case var .host(host):
                let isTop = !(host.parentID.map(moving.contains) ?? false)
                host.id = newID
                host.vaultID = vault
                host.keyID = mapKey(host.keyID, inherited: isTop ? inheritedKey(from: host.parentID) : nil, moving: moving)
                host.parentID = isTop ? parent : host.parentID.flatMap { idMap[$0] }
                host.extras["jumpHostIds"] = sameVault ? host.extras["jumpHostIds"] : nil
                host.metadata = ItemMetadata()
                return .host(host)
            case var .group(group):
                let isTop = !(group.parentID.map(moving.contains) ?? false)
                group.id = newID
                group.vaultID = vault
                group.keyID = mapKey(group.keyID, inherited: isTop ? inheritedKey(from: group.parentID) : nil, moving: moving)
                group.parentID = isTop ? parent : group.parentID.flatMap { idMap[$0] }
                group.metadata = ItemMetadata()
                return .group(group)
            case var .key(key):
                key.id = newID
                key.vaultID = vault
                key.metadata = ItemMetadata()
                return .key(key)
            case var .knownHost(knownHost):
                knownHost.id = newID
                knownHost.vaultID = vault
                knownHost.metadata = ItemMetadata()
                return .knownHost(knownHost)
            case let .unknown(_, _, document):
                return .unknown(id: newID, vaultID: vault, document: document)
            }
        }
        output.insert(contentsOf: copiedKeys.map { key in
            var key = key
            key.vaultID = vault
            return .key(key)
        }, at: 0)
        return output
    }

    /// Maps a key reference. In the same vault references stay. Across vaults a key that is part
    /// of the transfer maps to its new id; any other key is copied or dropped per the policy. A top
    /// item that only inherited a key from a group left behind gets that key explicitly when
    /// copying keys, so it still connects the same way.
    private mutating func mapKey(_ keyID: ItemID?, inherited: ItemID?, moving: Set<ItemID>) -> ItemID? {
        if sameVault { return keyID }
        let own = keyID.flatMap { source.keys[$0] == nil ? nil : $0 }
        guard let reference = own ?? inherited else { return nil }
        if moving.contains(reference) { return idMap[reference] }
        guard policy == .copyKeys, var key = source.keys[reference] else { return nil }
        if let existing = idMap[reference] { return existing }
        let newID = ItemID.random()
        idMap[reference] = newID
        key.id = newID
        key.metadata = ItemMetadata()
        copiedKeys.append(key)
        return newID
    }

    private func inheritedKey(from parent: ItemID?) -> ItemID? {
        ConfigResolver.ancestors(of: parent, vault: source.vault.id, groups: source.groups)
            .first { $0.keyID.map { source.keys[$0] != nil } ?? false }?.keyID
    }

    private func depth(_ groupID: ItemID) -> Int {
        ConfigResolver.ancestors(of: groupID, vault: source.vault.id, groups: source.groups).count
    }
}
