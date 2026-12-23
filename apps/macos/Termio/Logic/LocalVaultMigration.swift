import Foundation
import TermioCore

/// "Sign in to sync": moves what was created in "Local only" mode into the account. The personal
/// vault goes into the account's personal vault, every other local vault into a new shared vault
/// of the same name. Item ids are random and stay valid in a fresh vault, so references
/// (`parentID`, `keyID`) survive unchanged; only `vaultID` is rewritten. Keys come first, then
/// groups parents-first, then hosts and known hosts, so every reference exists when it is saved. `LocalVaultMove` does it.
enum LocalVaultMigration {
    static func items(from snapshot: VaultSnapshot, into vault: VaultID) -> [VaultItem] {
        var result: [VaultItem] = []
        for var key in snapshot.keys.values.sorted(by: { $0.metadata.createdAt < $1.metadata.createdAt }) {
            key.vaultID = vault
            result.append(.key(key))
        }
        func depth(_ group: HostGroup) -> Int {
            ConfigResolver.ancestors(of: group.parentID, vault: group.vaultID, groups: snapshot.groups).count
        }
        for var group in snapshot.groups.values.sorted(by: { (depth($0), $0.name) < (depth($1), $1.name) }) {
            // A parent outside the snapshot would dangle: the group lands at the root.
            if let parent = group.parentID, snapshot.groups[parent] == nil { group.parentID = nil }
            group.vaultID = vault
            result.append(.group(group))
        }
        for var host in snapshot.hosts.values.sorted(by: { $0.metadata.createdAt < $1.metadata.createdAt }) {
            if let parent = host.parentID, snapshot.groups[parent] == nil { host.parentID = nil }
            if let key = host.keyID, snapshot.keys[key] == nil { host.keyID = nil }
            host.vaultID = vault
            result.append(.host(host))
        }
        for var known in snapshot.knownHosts.values.sorted(by: { $0.addedAt < $1.addedAt }) {
            known.vaultID = vault
            result.append(.knownHost(known))
        }
        // Kinds a newer version of the app wrote. The tag list is not an item: tags are added one by one.
        for (id, document) in snapshot.unknown where document["kind"]?.stringValue != "tagList" {
            result.append(.unknown(id: id, vaultID: vault, document: document))
        }
        return result
    }

    /// What a person calls the item.
    static func name(of item: VaultItem) -> String {
        switch item {
        case let .host(host): host.label.nonBlank ?? host.address
        case let .group(group): group.name
        case let .key(key): key.label
        case let .knownHost(known): known.hostPattern
        case .unknown: "Unknown item"
        }
    }

    /// True when "Local only" holds anything worth migrating: an item in any vault, or a vault
    /// the user created.
    static func hasContent(_ local: any VaultRepository) async -> Bool {
        for vault in await local.vaults() {
            if vault.kind != .personal { return true }
            if let snapshot = try? await local.snapshot(of: vault.id), hasContent(snapshot) { return true }
        }
        return false
    }

    static func hasContent(_ snapshot: VaultSnapshot) -> Bool {
        !(snapshot.hosts.isEmpty && snapshot.groups.isEmpty && snapshot.keys.isEmpty && snapshot.knownHosts.isEmpty
            && snapshot.unknown.isEmpty)
    }
}
