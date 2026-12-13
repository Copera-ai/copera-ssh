import Foundation

/// `VaultRepository` kept in memory only. Phase 4 runs on it; nothing is written to disk
/// (plaintext never touches disk; the encrypted cache arrives with Phase 7).
public actor InMemoryVaultRepository: VaultRepository {
    var stores: [VaultID: VaultSnapshot] = [:]
    var order: [VaultID] = []
    private var subscribers: [UUID: AsyncStream<VaultChange>.Continuation] = [:]

    public init(vaults: [Vault] = []) {
        for vault in vaults {
            stores[vault.id] = .empty(vault)
            order.append(vault.id)
        }
    }

    /// A personal vault plus the given shared vault names, all empty.
    public static func standard(sharedVaults: [String] = []) -> InMemoryVaultRepository {
        var vaults = [Vault(id: .random(), name: "Personal", kind: .personal)]
        vaults += sharedVaults.map { Vault(id: .random(), name: $0, kind: .shared) }
        return InMemoryVaultRepository(vaults: vaults)
    }

    public func vaults() -> [Vault] { order.compactMap { stores[$0]?.vault } }

    public func addVault(_ vault: Vault) {
        guard stores[vault.id] == nil else { return }
        stores[vault.id] = .empty(vault)
        order.append(vault.id)
        notify(nil)
    }

    public func snapshot(of vault: VaultID) throws -> VaultSnapshot {
        guard let snapshot = stores[vault] else { throw VaultRepositoryError.vaultNotFound(vault) }
        return snapshot
    }

    public func save(_ item: VaultItem) throws {
        var snapshot = try snapshot(of: item.vaultID)
        try Self.validate(item, in: snapshot)
        Self.put(item, into: &snapshot)
        stores[item.vaultID] = snapshot
        notify(item.vaultID)
    }

    public func remove(_ ids: [ItemID], in vault: VaultID) throws {
        var snapshot = try snapshot(of: vault)
        Self.remove(ids, from: &snapshot)
        stores[vault] = snapshot
        notify(vault)
    }

    public func addTag(_ tag: String, in vault: VaultID) throws {
        var snapshot = try snapshot(of: vault)
        Self.register([tag], in: &snapshot)
        stores[vault] = snapshot
        notify(vault)
    }

    public func renameTag(_ tag: String, to newName: String, in vault: VaultID) throws {
        let target = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, target != tag else { return }
        var snapshot = try snapshot(of: vault)
        for (id, var host) in snapshot.hosts where host.tags.contains(tag) {
            host.tags = host.tags.reduce(into: []) { result, current in
                let renamed = current == tag ? target : current
                if !result.contains(renamed) { result.append(renamed) }
            }
            snapshot.hosts[id] = host
        }
        snapshot.tags.removeAll { $0 == tag }
        Self.register([target], in: &snapshot)
        stores[vault] = snapshot
        notify(vault)
    }

    public func deleteTag(_ tag: String, in vault: VaultID) throws {
        var snapshot = try snapshot(of: vault)
        for (id, var host) in snapshot.hosts where host.tags.contains(tag) {
            host.tags.removeAll { $0 == tag }
            snapshot.hosts[id] = host
        }
        snapshot.tags.removeAll { $0 == tag }
        stores[vault] = snapshot
        notify(vault)
    }

    public func changes() -> AsyncStream<VaultChange> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: VaultChange.self, bufferingPolicy: .bufferingNewest(16))
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        return stream
    }

    private func unsubscribe(_ id: UUID) { subscribers[id] = nil }

    func notify(_ vault: VaultID?) {
        for continuation in subscribers.values { continuation.yield(VaultChange(vaultID: vault)) }
    }

    // MARK: Pure helpers (shared with the transfer extension)

    package static func validate(_ item: VaultItem, in snapshot: VaultSnapshot) throws {
        func requireGroup(_ id: ItemID?) throws {
            guard let id else { return }
            guard snapshot.groups[id] != nil else { throw VaultRepositoryError.invalidReference(id) }
        }
        func requireKey(_ id: ItemID?) throws {
            guard let id else { return }
            guard snapshot.keys[id] != nil else { throw VaultRepositoryError.invalidReference(id) }
        }
        switch item {
        case let .host(host):
            try requireGroup(host.parentID)
            try requireKey(host.keyID)
        case let .group(group):
            try requireGroup(group.parentID)
            try requireKey(group.keyID)
            if group.parentID == group.id || snapshot.wouldCreateCycle(group: group.id, newParent: group.parentID) {
                throw VaultRepositoryError.cycle(group.id)
            }
        case .key, .knownHost, .unknown:
            break
        }
    }

    package static func put(_ item: VaultItem, into snapshot: inout VaultSnapshot) {
        let now = Date()
        switch item {
        case var .host(host):
            host.metadata.updatedAt = now
            host.tags = host.tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.uniqued()
            snapshot.hosts[host.id] = host
            register(host.tags, in: &snapshot)
        case var .group(group):
            group.metadata.updatedAt = now
            snapshot.groups[group.id] = group
        case var .key(key):
            key.metadata.updatedAt = now
            snapshot.keys[key.id] = key
        case var .knownHost(knownHost):
            knownHost.metadata.updatedAt = now
            snapshot.knownHosts[knownHost.id] = knownHost
        case let .unknown(id, _, document):
            snapshot.unknown[id] = document
        }
    }

    package static func remove(_ ids: [ItemID], from snapshot: inout VaultSnapshot) {
        for id in ids {
            if let group = snapshot.groups[id] {
                let tree = snapshot.subtree(of: id)
                for (hostID, var host) in snapshot.hosts where host.parentID.map(tree.contains) ?? false {
                    host.parentID = group.parentID
                    snapshot.hosts[hostID] = host
                }
                for groupID in tree { snapshot.groups[groupID] = nil }
            } else {
                snapshot.hosts[id] = nil
                snapshot.keys[id] = nil
                snapshot.knownHosts[id] = nil
                snapshot.unknown[id] = nil
            }
        }
    }

    package static func register(_ tags: [String], in snapshot: inout VaultSnapshot) {
        var all = snapshot.tags
        for tag in tags {
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !all.contains(trimmed) { all.append(trimmed) }
        }
        snapshot.tags = all.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}

extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }
}
