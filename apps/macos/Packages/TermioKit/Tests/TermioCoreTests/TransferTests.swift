import Foundation
@testable import TermioCore
import Testing

/// The new id of a transferred item (macros cannot nest, so this wraps `#require`).
private func mapped(_ map: [ItemID: ItemID], _ id: ItemID) throws -> ItemID {
    try #require(map[id])
}

/// Source vault: key K; group G (key K, tag-free) › sub-group G2; host H1 in G (inherits K),
/// host H2 in G2 (explicit K), host H3 at the root (explicit K, jump host extras).
private struct TransferFixture {
    let source = Fixture.vault("Vault Source")
    let destination = Fixture.vault("Vault Destination", kind: .shared)
    let repository: InMemoryVaultRepository
    let key: KeyItem
    let group: HostGroup
    let subGroup: HostGroup
    let inGroup: Host
    let inSubGroup: Host
    let atRoot: Host

    init() async throws {
        repository = InMemoryVaultRepository(vaults: [source, destination])
        key = KeyItem(vaultID: source.id, label: "Deploy Key", keyType: "ssh-ed25519", privateKey: "fixture-private")
        group = HostGroup(vaultID: source.id, name: "Prod", keyID: key.id)
        subGroup = HostGroup(vaultID: source.id, name: "Database", parentID: group.id)
        inGroup = Host(vaultID: source.id, address: "api.example.com", label: "API", parentID: group.id, tags: ["prod"])
        inSubGroup = Host(
            vaultID: source.id, address: "192.0.2.12", label: "DB", keyID: key.id, parentID: subGroup.id, tags: ["db"]
        )
        atRoot = Host(
            vaultID: source.id, address: "198.51.100.5", label: "Bastion", keyID: key.id,
            extras: ["jumpHostIds": .array([.string(inGroup.id.string)]), "agentForwarding": .bool(true)]
        )
        try await repository.save(.key(key))
        try await repository.save(.group(group))
        try await repository.save(.group(subGroup))
        for host in [inGroup, inSubGroup, atRoot] { try await repository.save(.host(host)) }
    }

    func sourceSnapshot() async throws -> VaultSnapshot { try await repository.snapshot(of: source.id) }
    func destinationSnapshot() async throws -> VaultSnapshot { try await repository.snapshot(of: destination.id) }

    func transfer(
        _ ids: [ItemID], mode: TransferMode = .copy, parent: ItemID? = nil, keys: KeyReferencePolicy = .copyKeys
    ) async throws -> [ItemID: ItemID] {
        try await repository.transfer(TransferRequest(ids: ids, from: source.id, to: destination.id, mode: mode, destinationParent: parent, keys: keys))
    }
}

struct TransferTests {
    @Test func copyGroupCarriesSubtreeWithNewIDs() async throws {
        let fixture = try await TransferFixture()
        let map = try await fixture.transfer([fixture.group.id])
        let target = try await fixture.destinationSnapshot()

        let oldIDs: Set<ItemID> = [fixture.group.id, fixture.subGroup.id, fixture.inGroup.id, fixture.inSubGroup.id, fixture.key.id]
        #expect(Set(map.keys) == oldIDs)
        #expect(Set(map.values).isDisjoint(with: oldIDs))
        #expect(Set(map.values).count == oldIDs.count)

        let newGroup = try #require(map[fixture.group.id])
        let newSub = try #require(map[fixture.subGroup.id])
        let newKey = try #require(map[fixture.key.id])
        #expect(target.groups[newGroup]?.parentID == nil)
        #expect(target.groups[newSub]?.parentID == newGroup)
        #expect(target.hosts[try mapped(map, fixture.inGroup.id)]?.parentID == newGroup)
        #expect(target.hosts[try mapped(map, fixture.inSubGroup.id)]?.parentID == newSub)
        #expect(target.hosts.count == 2 && target.groups.count == 2)

        #expect(target.groups[newGroup]?.keyID == newKey)
        #expect(target.hosts[try mapped(map, fixture.inSubGroup.id)]?.keyID == newKey)
        #expect(target.keys.count == 1)
        #expect(target.keys[newKey]?.label == "Deploy Key")
        #expect(target.keys[newKey]?.privateKey == "fixture-private")

        #expect(target.hosts.values.allSatisfy { $0.vaultID == fixture.destination.id })
        #expect(target.groups.values.allSatisfy { $0.vaultID == fixture.destination.id })
        #expect(target.keys.values.allSatisfy { $0.vaultID == fixture.destination.id })

        let original = try await fixture.sourceSnapshot()
        #expect(original.groups.count == 2 && original.hosts.count == 3 && original.keys.count == 1)
    }

    @Test func copiedHostsResolveTheSameKey() async throws {
        let fixture = try await TransferFixture()
        let map = try await fixture.transfer([fixture.group.id])
        let target = try await fixture.destinationSnapshot()
        let host = try #require(target.hosts[try mapped(map, fixture.inGroup.id)])
        let config = target.effectiveConfig(for: host)
        #expect(config.keyID == map[fixture.key.id])
    }

    @Test func dropKeysRemovesKeyIDs() async throws {
        let fixture = try await TransferFixture()
        let map = try await fixture.transfer([fixture.group.id, fixture.atRoot.id], keys: .dropKeys)
        let target = try await fixture.destinationSnapshot()
        #expect(target.keys.isEmpty)
        #expect(target.groups.values.allSatisfy { $0.keyID == nil })
        #expect(target.hosts.values.allSatisfy { $0.keyID == nil })
        #expect(map[fixture.key.id] == nil)
    }

    @Test func sharedKeyIsCopiedOnce() async throws {
        let fixture = try await TransferFixture()
        let map = try await fixture.transfer([fixture.atRoot.id, fixture.inSubGroup.id, fixture.group.id])
        let target = try await fixture.destinationSnapshot()
        #expect(target.keys.count == 1)
        let newKey = try #require(map[fixture.key.id])
        #expect(target.hosts.values.allSatisfy { $0.keyID == nil || $0.keyID == newKey })
    }

    @Test func explicitlyTransferredKeyIsNotDuplicated() async throws {
        let fixture = try await TransferFixture()
        let map = try await fixture.transfer([fixture.atRoot.id, fixture.key.id], keys: .dropKeys)
        let target = try await fixture.destinationSnapshot()
        let newKey = try #require(map[fixture.key.id])
        #expect(target.keys.count == 1)
        #expect(target.hosts[try mapped(map, fixture.atRoot.id)]?.keyID == newKey)
    }

    @Test func inheritedKeyBecomesExplicitWithCopyKeys() async throws {
        let fixture = try await TransferFixture()
        let map = try await fixture.transfer([fixture.inGroup.id])
        let target = try await fixture.destinationSnapshot()
        let host = try #require(target.hosts[try mapped(map, fixture.inGroup.id)])
        let newKey = try #require(map[fixture.key.id])
        #expect(host.keyID == newKey)
        #expect(host.parentID == nil)
        #expect(target.keys[newKey] != nil)
    }

    @Test func inheritedKeyIsDroppedWithDropKeys() async throws {
        let fixture = try await TransferFixture()
        let map = try await fixture.transfer([fixture.inGroup.id], keys: .dropKeys)
        let target = try await fixture.destinationSnapshot()
        #expect(target.hosts[try mapped(map, fixture.inGroup.id)]?.keyID == nil)
        #expect(target.keys.isEmpty)
    }

    @Test func subGroupLeftBehindParentGetsInheritedKey() async throws {
        let fixture = try await TransferFixture()
        let map = try await fixture.transfer([fixture.subGroup.id])
        let target = try await fixture.destinationSnapshot()
        let newSub = try #require(map[fixture.subGroup.id])
        #expect(target.groups[newSub]?.parentID == nil)
        #expect(target.groups[newSub]?.keyID == map[fixture.key.id])
    }

    /// Regression: a dangling host `keyID` is skipped like the resolver does, so the group's key
    /// is copied and set on the copy.
    @Test func danglingHostKeyFallsBackToGroupKey() async throws {
        let fixture = try await TransferFixture()
        let stale = KeyItem(vaultID: fixture.source.id, label: "Old Key", keyType: "ssh-ed25519")
        try await fixture.repository.save(.key(stale))
        let host = Host(vaultID: fixture.source.id, address: "192.0.2.30", keyID: stale.id, parentID: fixture.group.id)
        try await fixture.repository.save(.host(host))
        try await fixture.repository.remove([stale.id], in: fixture.source.id)

        let map = try await fixture.transfer([host.id])
        let target = try await fixture.destinationSnapshot()
        let copy = try #require(target.hosts[try mapped(map, host.id)])
        let newKey = try mapped(map, fixture.key.id)
        #expect(copy.keyID == newKey)
        #expect(target.keys[newKey]?.label == "Deploy Key")
        #expect(target.keys.count == 1)
        #expect(target.effectiveConfig(for: copy).keyID == newKey)
    }

    @Test func jumpHostIDsDroppedAcrossVaultsOtherExtrasKept() async throws {
        let fixture = try await TransferFixture()
        let map = try await fixture.transfer([fixture.atRoot.id])
        let target = try await fixture.destinationSnapshot()
        let host = try #require(target.hosts[try mapped(map, fixture.atRoot.id)])
        #expect(host.extras["jumpHostIds"] == nil)
        #expect(host.extras["agentForwarding"] == .bool(true))
    }

    @Test func copyWithinSameVaultKeepsReferences() async throws {
        let fixture = try await TransferFixture()
        let map = try await fixture.repository.transfer(TransferRequest(
            ids: [fixture.atRoot.id, fixture.inGroup.id], from: fixture.source.id, to: fixture.source.id, mode: .copy,
            destinationParent: nil, keys: .dropKeys
        ))
        let snapshot = try await fixture.sourceSnapshot()
        #expect(snapshot.hosts.count == 5)
        #expect(snapshot.keys.count == 1)
        let copy = try #require(snapshot.hosts[try mapped(map, fixture.atRoot.id)])
        #expect(copy.keyID == fixture.key.id)
        #expect(copy.extras["jumpHostIds"] == fixture.atRoot.extras["jumpHostIds"])
        let inherited = try #require(snapshot.hosts[try mapped(map, fixture.inGroup.id)])
        #expect(inherited.parentID == nil)
    }

    @Test func moveDeletesSourceItems() async throws {
        let fixture = try await TransferFixture()
        let map = try await fixture.transfer([fixture.group.id], mode: .move)
        let original = try await fixture.sourceSnapshot()
        #expect(original.groups.isEmpty)
        #expect(Set(original.hosts.keys) == [fixture.atRoot.id])
        #expect(original.keys[fixture.key.id] != nil)
        let target = try await fixture.destinationSnapshot()
        #expect(target.groups.count == 2 && target.hosts.count == 2)
        #expect(map.count == 5)
    }

    @Test func moveHostOnly() async throws {
        let fixture = try await TransferFixture()
        _ = try await fixture.transfer([fixture.inSubGroup.id], mode: .move, keys: .dropKeys)
        let original = try await fixture.sourceSnapshot()
        #expect(original.hosts[fixture.inSubGroup.id] == nil)
        #expect(original.groups.count == 2)
        #expect(try await fixture.destinationSnapshot().hosts.count == 1)
    }

    @Test func moveWithinSameVaultIsNoOp() async throws {
        let fixture = try await TransferFixture()
        let before = try await fixture.sourceSnapshot()
        let map = try await fixture.repository.transfer(TransferRequest(
            ids: [fixture.group.id], from: fixture.source.id, to: fixture.source.id, mode: .move, destinationParent: nil,
            keys: .copyKeys
        ))
        #expect(map.isEmpty)
        #expect(try await fixture.sourceSnapshot() == before)
    }

    @Test func topItemsLandUnderDestinationParent() async throws {
        let fixture = try await TransferFixture()
        let parent = HostGroup(vaultID: fixture.destination.id, name: "Imported")
        try await fixture.repository.save(.group(parent))
        let map = try await fixture.transfer([fixture.group.id, fixture.atRoot.id], parent: parent.id)
        let target = try await fixture.destinationSnapshot()
        let newGroup = try #require(map[fixture.group.id])
        #expect(target.groups[newGroup]?.parentID == parent.id)
        #expect(target.groups[try mapped(map, fixture.subGroup.id)]?.parentID == newGroup)
        #expect(target.hosts[try mapped(map, fixture.atRoot.id)]?.parentID == parent.id)
    }

    @Test func invalidDestinationParentThrows() async throws {
        let fixture = try await TransferFixture()
        let missing = ItemID.random()
        await #expect(throws: VaultRepositoryError.invalidReference(missing)) {
            try await fixture.transfer([fixture.atRoot.id], parent: missing)
        }
        await #expect(throws: VaultRepositoryError.invalidReference(fixture.group.id)) {
            try await fixture.transfer([fixture.atRoot.id], parent: fixture.group.id)
        }
        #expect(try await fixture.destinationSnapshot().hosts.isEmpty)
    }

    @Test func unknownItemThrowsAndWritesNothing() async throws {
        let fixture = try await TransferFixture()
        let missing = ItemID.random()
        await #expect(throws: VaultRepositoryError.itemNotFound(missing)) {
            try await fixture.transfer([fixture.atRoot.id, missing])
        }
        #expect(try await fixture.destinationSnapshot().hosts.isEmpty)
    }

    @Test func missingVaultThrows() async throws {
        let fixture = try await TransferFixture()
        let missing = VaultID.random()
        await #expect(throws: VaultRepositoryError.vaultNotFound(missing)) {
            try await fixture.repository.transfer(TransferRequest(
                ids: [fixture.atRoot.id], from: fixture.source.id, to: missing, mode: .copy, destinationParent: nil, keys: .copyKeys
            ))
        }
    }

    @Test func tagsAreRegisteredInDestination() async throws {
        let fixture = try await TransferFixture()
        _ = try await fixture.transfer([fixture.group.id])
        #expect(try await fixture.destinationSnapshot().tags == ["db", "prod"])
    }

    @Test func otherKindsGetNewIDs() async throws {
        let fixture = try await TransferFixture()
        let knownHost = KnownHost(vaultID: fixture.source.id, hostPattern: "a.example.com", keyType: "ssh-ed25519", publicKey: "AAAA")
        let unknownID = ItemID.random()
        let document: [String: JSONValue] = ["kind": .string("snippet"), "script": .string("echo fixture")]
        try await fixture.repository.save(.knownHost(knownHost))
        try await fixture.repository.save(.unknown(id: unknownID, vaultID: fixture.source.id, document: document))
        let map = try await fixture.transfer([knownHost.id, unknownID])
        let target = try await fixture.destinationSnapshot()
        #expect(target.knownHosts[try mapped(map, knownHost.id)]?.hostPattern == "a.example.com")
        #expect(target.unknown[try mapped(map, unknownID)] == document)
    }

    @Test func transferNotifiesBothVaultsOnMove() async throws {
        let fixture = try await TransferFixture()
        let stream = await fixture.repository.changes()
        _ = try await fixture.transfer([fixture.atRoot.id], mode: .move)
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next() == VaultChange(vaultID: fixture.destination.id))
        #expect(await iterator.next() == VaultChange(vaultID: fixture.source.id))
    }
}
