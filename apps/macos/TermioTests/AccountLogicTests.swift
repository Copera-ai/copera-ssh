import APIKit
import Foundation
import SyncKit
import TermioCore
import Testing

@Suite struct LocalVaultMigrationTests {
    @Test func movesEveryItemKeepingReferences() async throws {
        let local = Vault(id: .random(), name: "Personal", kind: .personal)
        let source = InMemoryVaultRepository(vaults: [local])
        let key = KeyItem(vaultID: local.id, label: "deploy", keyType: "ed25519")
        let parent = HostGroup(vaultID: local.id, name: "Prod")
        let child = HostGroup(vaultID: local.id, name: "Web", parentID: parent.id)
        let host = Host(vaultID: local.id, address: "192.0.2.55", keyID: key.id, parentID: child.id, tags: ["web"])
        for item in [VaultItem.key(key), .group(parent), .group(child), .host(host)] { try await source.save(item) }
        try await source.addTag("web", in: local.id)

        let synced = Vault(id: .random(), name: "Personal", kind: .personal)
        let destination = InMemoryVaultRepository(vaults: [synced])
        let count = try await LocalVaultMigration.copy(local.id, from: source, to: destination, vault: synced.id)

        #expect(count == 4)
        let result = try await destination.snapshot(of: synced.id)
        let moved = try #require(result.hosts[host.id])
        #expect(moved.vaultID == synced.id)
        #expect(moved.keyID == key.id)
        #expect(moved.parentID == child.id)
        #expect(result.groups[child.id]?.parentID == parent.id)
        #expect(result.tags.contains("web"))
    }

    @Test func dropsDanglingReferencesAndOrdersParentsFirst() {
        let vault = VaultID.random()
        let parent = HostGroup(vaultID: vault, name: "A")
        let child = HostGroup(vaultID: vault, name: "B", parentID: parent.id)
        let orphan = Host(vaultID: vault, address: "192.0.2.56", keyID: .random(), parentID: .random())
        var snapshot = VaultSnapshot.empty(Vault(id: vault, name: "Personal", kind: .personal))
        snapshot.groups = [child.id: child, parent.id: parent]
        snapshot.hosts = [orphan.id: orphan]

        let items = LocalVaultMigration.items(from: snapshot, into: .random())
        let groupOrder = items.compactMap { item -> ItemID? in
            if case let .group(group) = item { return group.id }
            return nil
        }
        #expect(groupOrder == [parent.id, child.id])
        guard case let .host(host) = items.last else { Issue.record("host missing"); return }
        #expect(host.parentID == nil)
        #expect(host.keyID == nil)
        #expect(LocalVaultMigration.hasContent(snapshot))
    }
}

@Suite struct RoutingVaultRepositoryTests {
    @Test func swapsBackendAndAnnouncesIt() async throws {
        let first = InMemoryVaultRepository(vaults: [Vault(id: .random(), name: "Local", kind: .personal)])
        let second = InMemoryVaultRepository(vaults: [Vault(id: .random(), name: "Synced", kind: .personal)])
        let router = RoutingVaultRepository(first)
        #expect(await router.vaults().map(\.name) == ["Local"])

        let stream = await router.changes()
        var iterator = stream.makeAsyncIterator()
        await router.use(second)
        let change = await iterator.next()
        #expect(change?.vaultID == nil)
        #expect(await router.vaults().map(\.name) == ["Synced"])

        // Changes of the new backend reach existing subscribers.
        let vault = try #require(await second.vaults().first)
        try await router.save(.host(Host(vaultID: vault.id, address: "192.0.2.57")))
        let next = await iterator.next()
        #expect(next?.vaultID == vault.id)
    }
}

@Suite struct AccountCopyTests {
    @Test func usesTheErrorsOwnWording() {
        #expect(AccountCopy.describe(SyncError.unsyncedChanges(1)) == SyncError.unsyncedChanges(1).localizedDescription)
        #expect(AccountCopy.describe(SyncError.unsyncedChanges(3)).hasPrefix("3 changes"))
        #expect(AccountCopy.describe(APIClientError.transport("offline")).contains("Cannot reach"))
        #expect(AccountCopy.describe(LocalVaultError.keyMissing) == LocalVaultError.keyMissing.localizedDescription)
        #expect(!AccountCopy.describe(SyncError.waitingForKey(.random())).contains("SyncError"))
        #expect(AccountCopy.describe(CocoaError(.fileNoSuchFile)) == "Something went wrong. Try again.")
    }

    @Test func splitsRecoveryKeyGroups() {
        #expect(AccountCopy.groups(of: "AAAA-BBBB-CCCC") == ["AAAA", "BBBB", "CCCC"])
    }
}
