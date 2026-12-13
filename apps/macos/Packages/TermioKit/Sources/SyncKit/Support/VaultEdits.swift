import Foundation
import TermioCore

/// The pure snapshot edits behind every `VaultRepository` write, shared by the synced and the
/// local-only repository. Each returns the new snapshot; the caller persists the difference.
enum VaultEdits {
    typealias Write = (id: ItemID, document: ItemCodec.Document?)

    static func saving(_ item: VaultItem, in snapshot: VaultSnapshot) throws -> VaultSnapshot {
        var snapshot = snapshot
        try SnapshotRules.validate(item, in: snapshot)
        SnapshotRules.put(item, into: &snapshot)
        return snapshot
    }

    static func removing(_ ids: [ItemID], from snapshot: VaultSnapshot) -> VaultSnapshot {
        var snapshot = snapshot
        SnapshotRules.remove(ids, from: &snapshot)
        return snapshot
    }

    static func addingTag(_ tag: String, to snapshot: VaultSnapshot) -> VaultSnapshot {
        var snapshot = snapshot
        SnapshotRules.register([tag], in: &snapshot)
        return snapshot
    }

    /// nil when there is nothing to do (blank or unchanged name).
    static func renamingTag(_ tag: String, to newName: String, in snapshot: VaultSnapshot) -> VaultSnapshot? {
        let target = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, target != tag else { return nil }
        var snapshot = snapshot
        for (id, var host) in snapshot.hosts where host.tags.contains(tag) {
            var seen: Set<String> = []
            host.tags = host.tags.map { $0 == tag ? target : $0 }.filter { seen.insert($0).inserted }
            snapshot.hosts[id] = host
        }
        snapshot.tags.removeAll { $0 == tag }
        SnapshotRules.register([target], in: &snapshot)
        return snapshot
    }

    static func deletingTag(_ tag: String, in snapshot: VaultSnapshot) -> VaultSnapshot {
        var snapshot = snapshot
        for (id, var host) in snapshot.hosts where host.tags.contains(tag) {
            host.tags.removeAll { $0 == tag }
            snapshot.hosts[id] = host
        }
        snapshot.tags.removeAll { $0 == tag }
        return snapshot
    }

    struct Transfer {
        var target: VaultSnapshot
        /// The source after a move (nil for a copy).
        var source: VaultSnapshot?
        var idMap: [ItemID: ItemID]
    }

    /// §10: commit `target` first, then `source`, so a failure leaves a duplicate, never a loss.
    /// nil for a move inside one vault (nothing to do).
    static func transfer(_ request: TransferRequest, source: VaultSnapshot, target: VaultSnapshot) throws -> Transfer? {
        if request.source == request.destination, request.mode == .move { return nil }
        if let parent = request.destinationParent, target.groups[parent] == nil {
            throw VaultRepositoryError.invalidReference(parent)
        }
        let plan = try SnapshotRules.planTransfer(request, source: source)
        var newTarget = target
        for item in plan.items { SnapshotRules.put(item, into: &newTarget) }
        var newSource: VaultSnapshot?
        if request.mode == .move {
            var remaining = request.source == request.destination ? newTarget : source
            let groups = plan.moved.compactMap { item -> ItemID? in
                if case let .group(group) = item { return group.id }
                return nil
            }
            SnapshotRules.remove(plan.moved.map(\.id).filter { !groups.contains($0) }, from: &remaining)
            SnapshotRules.remove(groups, from: &remaining)
            newSource = remaining
        }
        return Transfer(target: newTarget, source: newSource, idMap: plan.idMap)
    }

    /// Items whose §8.2 document differs between the two snapshots (nil document = removed).
    static func diff(_ old: VaultSnapshot, _ new: VaultSnapshot) -> [Write] {
        Set(old.allItemIDs).union(new.allItemIDs).sorted().compactMap { id in
            let before = old.item(id).map(ItemDocument.encode)
            let after = new.item(id).map(ItemDocument.encode)
            return before == after ? nil : (id, after)
        }
    }

    /// Makes the `tagList` items match `snapshot.tags` (updating the snapshot's unknown items) and
    /// returns the writes that does.
    static func reconcileTagList(_ snapshot: inout VaultSnapshot, previous: VaultSnapshot) -> [Write] {
        let lists = snapshot.unknown.filter { TagList.isTagList($0.value) }.sorted { $0.key < $1.key }
        let stored = Set(lists.flatMap { TagList.tags($0.value) }).union(previous.hosts.values.flatMap(\.tags))
        if Set(snapshot.tags) == stored, lists.count <= 1 { return [] }
        if lists.isEmpty, snapshot.tags.isEmpty { return [] }
        let primary = lists.first?.key ?? .random()
        var document = lists.first?.value ?? ["kind": .string(TagList.kind)]
        document["tags"] = .array(snapshot.tags.map(TermioCore.JSONValue.string))
        snapshot.unknown[primary] = document
        var writes: [Write] = [(primary, document)]
        for extra in lists.dropFirst() {
            snapshot.unknown[extra.key] = nil
            writes.append((extra.key, nil))
        }
        return writes
    }

    /// Builds a snapshot from decrypted documents (tags = host tags ∪ every `tagList`).
    static func makeSnapshot(vault: Vault, documents: [ItemID: ItemCodec.Document]) -> VaultSnapshot {
        var snapshot = VaultSnapshot.empty(vault)
        var tags: [String] = []
        for (id, document) in documents {
            switch ItemDocument.decode(document, id: id, vaultID: vault.id) {
            case let .host(host):
                snapshot.hosts[id] = host
                tags += host.tags
            case let .group(group): snapshot.groups[id] = group
            case let .key(key): snapshot.keys[id] = key
            case let .knownHost(knownHost): snapshot.knownHosts[id] = knownHost
            case let .unknown(_, _, document):
                snapshot.unknown[id] = document
                if TagList.isTagList(document) { tags += TagList.tags(document) }
            }
        }
        SnapshotRules.register(tags, in: &snapshot)
        return snapshot
    }
}

extension VaultSnapshot {
    var allItemIDs: [ItemID] {
        Array(hosts.keys) + Array(groups.keys) + Array(keys.keys) + Array(knownHosts.keys) + Array(unknown.keys)
    }
}
