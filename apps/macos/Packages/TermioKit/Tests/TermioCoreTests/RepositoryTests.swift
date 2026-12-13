import Foundation
@testable import TermioCore
import Testing

struct RepositoryTests {
    let vault = Fixture.vault("Vault Alpha")
    let other = Fixture.vault("Vault Beta", kind: .shared)

    private func makeRepository() -> InMemoryVaultRepository {
        InMemoryVaultRepository(vaults: [vault, other])
    }

    @Test func vaultsKeepOrder() async {
        let repository = makeRepository()
        #expect(await repository.vaults() == [vault, other])
        await repository.addVault(vault)
        #expect(await repository.vaults().count == 2)
        let third = Fixture.vault("Vault Gamma")
        await repository.addVault(third)
        #expect(await repository.vaults().map(\.id) == [vault.id, other.id, third.id])
    }

    @Test func standardHasPersonalFirst() async {
        let repository = InMemoryVaultRepository.standard(sharedVaults: ["Team Fixture"])
        let vaults = await repository.vaults()
        #expect(vaults.map(\.kind) == [.personal, .shared])
        #expect(vaults.map(\.name) == ["Personal", "Team Fixture"])
    }

    @Test func snapshotOfMissingVaultThrows() async {
        let repository = makeRepository()
        let missing = VaultID.random()
        await #expect(throws: VaultRepositoryError.vaultNotFound(missing)) { try await repository.snapshot(of: missing) }
        let host = Host(vaultID: missing, address: "web.example.com")
        await #expect(throws: VaultRepositoryError.vaultNotFound(missing)) { try await repository.save(.host(host)) }
    }

    @Test func saveStoresEveryKind() async throws {
        let repository = makeRepository()
        let key = KeyItem(vaultID: vault.id, label: "Deploy Key", keyType: "ssh-ed25519")
        let group = HostGroup(vaultID: vault.id, name: "Prod", keyID: key.id)
        let host = Host(vaultID: vault.id, address: "web.example.com", keyID: key.id, parentID: group.id)
        let knownHost = KnownHost(vaultID: vault.id, hostPattern: "web.example.com", keyType: "ssh-ed25519", publicKey: "AAAAfixture")
        let unknownID = ItemID.random()
        let document: [String: JSONValue] = ["kind": .string("snippet"), "script": .string("echo fixture")]
        for item: VaultItem in [
            .key(key), .group(group), .host(host), .knownHost(knownHost),
            .unknown(id: unknownID, vaultID: vault.id, document: document),
        ] {
            try await repository.save(item)
        }
        let snapshot = try await repository.snapshot(of: vault.id)
        #expect(snapshot.keys[key.id]?.label == "Deploy Key")
        #expect(snapshot.groups[group.id]?.name == "Prod")
        #expect(snapshot.hosts[host.id]?.address == "web.example.com")
        #expect(snapshot.knownHosts[knownHost.id] != nil)
        #expect(snapshot.item(unknownID) == .unknown(id: unknownID, vaultID: vault.id, document: document))
        #expect(try await repository.snapshot(of: other.id).hosts.isEmpty)
    }

    @Test func saveRejectsMissingParent() async {
        let repository = makeRepository()
        let missing = ItemID.random()
        let host = Host(vaultID: vault.id, address: "web.example.com", parentID: missing)
        await #expect(throws: VaultRepositoryError.invalidReference(missing)) { try await repository.save(.host(host)) }
    }

    @Test func saveRejectsWrongKindReferences() async throws {
        let repository = makeRepository()
        let key = KeyItem(vaultID: vault.id, label: "Deploy Key", keyType: "ssh-ed25519")
        let group = HostGroup(vaultID: vault.id, name: "Prod")
        try await repository.save(.key(key))
        try await repository.save(.group(group))

        let parentIsKey = Host(vaultID: vault.id, address: "web.example.com", parentID: key.id)
        await #expect(throws: VaultRepositoryError.invalidReference(key.id)) { try await repository.save(.host(parentIsKey)) }
        let keyIsGroup = Host(vaultID: vault.id, address: "web.example.com", keyID: group.id)
        await #expect(throws: VaultRepositoryError.invalidReference(group.id)) { try await repository.save(.host(keyIsGroup)) }
        let groupKeyIsGroup = HostGroup(vaultID: vault.id, name: "Sub", keyID: group.id)
        await #expect(throws: VaultRepositoryError.invalidReference(group.id)) { try await repository.save(.group(groupKeyIsGroup)) }
    }

    @Test func saveRejectsReferencesIntoAnotherVault() async throws {
        let repository = makeRepository()
        let foreignKey = KeyItem(vaultID: other.id, label: "Foreign Key", keyType: "ssh-ed25519")
        let foreignGroup = HostGroup(vaultID: other.id, name: "Foreign")
        try await repository.save(.key(foreignKey))
        try await repository.save(.group(foreignGroup))

        let host = Host(vaultID: vault.id, address: "web.example.com", keyID: foreignKey.id)
        await #expect(throws: VaultRepositoryError.invalidReference(foreignKey.id)) { try await repository.save(.host(host)) }
        let group = HostGroup(vaultID: vault.id, name: "Local", parentID: foreignGroup.id)
        await #expect(throws: VaultRepositoryError.invalidReference(foreignGroup.id)) { try await repository.save(.group(group)) }
        #expect(try await repository.snapshot(of: vault.id).hosts.isEmpty)
    }

    @Test func saveRejectsGroupCycles() async throws {
        let repository = makeRepository()
        var groupA = HostGroup(vaultID: vault.id, name: "A")
        let groupB = HostGroup(vaultID: vault.id, name: "B", parentID: groupA.id)
        let groupC = HostGroup(vaultID: vault.id, name: "C", parentID: groupB.id)
        try await repository.save(.group(groupA))
        try await repository.save(.group(groupB))
        try await repository.save(.group(groupC))

        groupA.parentID = groupC.id
        await #expect(throws: VaultRepositoryError.cycle(groupA.id)) { try await repository.save(.group(groupA)) }
        groupA.parentID = groupA.id
        await #expect(throws: VaultRepositoryError.cycle(groupA.id)) { try await repository.save(.group(groupA)) }
        #expect(try await repository.snapshot(of: vault.id).groups[groupA.id]?.parentID == nil)
    }

    @Test func saveDedupesHostTagsAndStampsUpdatedAt() async throws {
        let repository = makeRepository()
        let old = ItemMetadata(createdAt: Fixture.date(0))
        let host = Host(vaultID: vault.id, address: "web.example.com", tags: ["prod", "prod", "web"], metadata: old)
        try await repository.save(.host(host))
        let stored = try #require(try await repository.snapshot(of: vault.id).hosts[host.id])
        #expect(stored.tags == ["prod", "web"])
        #expect(stored.metadata.createdAt == old.createdAt)
        #expect(stored.metadata.updatedAt > old.updatedAt)
    }

    @Test func removeGroupRemovesSubtreeAndReparentsHosts() async throws {
        let repository = makeRepository()
        let top = HostGroup(vaultID: vault.id, name: "Top")
        let removed = HostGroup(vaultID: vault.id, name: "Removed", parentID: top.id)
        let child = HostGroup(vaultID: vault.id, name: "Child", parentID: removed.id)
        let grandchild = HostGroup(vaultID: vault.id, name: "Grandchild", parentID: child.id)
        let sibling = HostGroup(vaultID: vault.id, name: "Sibling", parentID: top.id)
        for group in [top, removed, child, grandchild, sibling] { try await repository.save(.group(group)) }
        let inRemoved = Host(vaultID: vault.id, address: "a.example.com", parentID: removed.id)
        let inGrandchild = Host(vaultID: vault.id, address: "b.example.com", parentID: grandchild.id)
        let inSibling = Host(vaultID: vault.id, address: "c.example.com", parentID: sibling.id)
        for host in [inRemoved, inGrandchild, inSibling] { try await repository.save(.host(host)) }

        try await repository.remove([removed.id], in: vault.id)
        let snapshot = try await repository.snapshot(of: vault.id)
        #expect(Set(snapshot.groups.keys) == [top.id, sibling.id])
        #expect(snapshot.hosts[inRemoved.id]?.parentID == top.id)
        #expect(snapshot.hosts[inGrandchild.id]?.parentID == top.id)
        #expect(snapshot.hosts[inSibling.id]?.parentID == sibling.id)
    }

    @Test func removeTopGroupMovesHostsToRoot() async throws {
        let repository = makeRepository()
        let group = HostGroup(vaultID: vault.id, name: "Top")
        let host = Host(vaultID: vault.id, address: "a.example.com", parentID: group.id)
        try await repository.save(.group(group))
        try await repository.save(.host(host))
        try await repository.remove([group.id], in: vault.id)
        let snapshot = try await repository.snapshot(of: vault.id)
        #expect(snapshot.groups.isEmpty)
        #expect(snapshot.hosts[host.id]?.parentID == nil)
    }

    @Test func removeKeyLeavesDanglingReference() async throws {
        let repository = makeRepository()
        let key = KeyItem(vaultID: vault.id, label: "Deploy Key", keyType: "ssh-ed25519")
        let host = Host(vaultID: vault.id, address: "a.example.com", keyID: key.id)
        try await repository.save(.key(key))
        try await repository.save(.host(host))
        try await repository.remove([key.id], in: vault.id)

        let snapshot = try await repository.snapshot(of: vault.id)
        let stored = try #require(snapshot.hosts[host.id])
        #expect(snapshot.keys.isEmpty)
        #expect(stored.keyID == key.id)
        let config = snapshot.effectiveConfig(for: stored)
        #expect(config.keyID == nil && config.keySource == .unset)
        #expect(ItemDocument.encode(.host(stored))["keyId"] == .string(key.id.string))
    }

    @Test func removeIgnoresUnknownIDsAndRemovesOtherKinds() async throws {
        let repository = makeRepository()
        let host = Host(vaultID: vault.id, address: "a.example.com")
        let knownHost = KnownHost(vaultID: vault.id, hostPattern: "a.example.com", keyType: "ssh-ed25519", publicKey: "AAAA")
        let unknownID = ItemID.random()
        try await repository.save(.host(host))
        try await repository.save(.knownHost(knownHost))
        try await repository.save(.unknown(id: unknownID, vaultID: vault.id, document: ["kind": .string("snippet")]))
        try await repository.remove([.random(), host.id, knownHost.id, unknownID], in: vault.id)
        let snapshot = try await repository.snapshot(of: vault.id)
        #expect(snapshot.hosts.isEmpty && snapshot.knownHosts.isEmpty && snapshot.unknown.isEmpty)
    }

    @Test func duplicateCreatesNewID() async throws {
        let repository = makeRepository()
        let host = Host(vaultID: vault.id, address: "a.example.com", label: "Web", tags: ["prod"])
        try await repository.save(.host(host))
        let copy = try await repository.duplicate(.host(host))
        #expect(copy.id != host.id)
        let snapshot = try await repository.snapshot(of: vault.id)
        #expect(snapshot.hosts.count == 2)
        #expect(snapshot.hosts[copy.id]?.label == "Web")
        #expect(snapshot.hosts[copy.id]?.tags == ["prod"])
    }

    @Test func changesYieldAfterSave() async throws {
        let repository = makeRepository()
        let stream = await repository.changes()
        try await repository.save(.host(Host(vaultID: vault.id, address: "a.example.com")))
        var iterator = stream.makeAsyncIterator()
        let change = await iterator.next()
        #expect(change == VaultChange(vaultID: vault.id))
    }

    @Test func eachSubscriptionIsIndependent() async throws {
        let repository = makeRepository()
        let first = await repository.changes()
        let second = await repository.changes()
        try await repository.addTag("prod", in: other.id)
        var firstIterator = first.makeAsyncIterator()
        var secondIterator = second.makeAsyncIterator()
        #expect(await firstIterator.next() == VaultChange(vaultID: other.id))
        #expect(await secondIterator.next() == VaultChange(vaultID: other.id))
    }

    @Test func addVaultNotifiesVaultList() async {
        let repository = makeRepository()
        let stream = await repository.changes()
        await repository.addVault(Fixture.vault("Vault Gamma"))
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next() == VaultChange(vaultID: nil))
    }
}
