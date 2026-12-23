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

        let synced = Vault(id: .random(), name: "Personal", kind: .personal)
        let destination = InMemoryVaultRepository(vaults: [synced])
        let items = try await LocalVaultMigration.items(from: source.snapshot(of: local.id), into: synced.id)
        #expect(items.count == 4)
        for item in items { try await destination.save(item) }
        let result = try await destination.snapshot(of: synced.id)
        let moved = try #require(result.hosts[host.id])
        #expect(moved.vaultID == synced.id)
        #expect(moved.keyID == key.id)
        #expect(moved.parentID == child.id)
        #expect(result.groups[child.id]?.parentID == parent.id)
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

    @Test func aVaultIsSyncedOnlyWhenNothingWaits() {
        #expect(AccountCopy.status(VaultSyncStatus(phase: .synced)) == nil)
        #expect(AccountCopy.status(VaultSyncStatus(phase: .synced, pendingChanges: 1)) == "1 change waiting to sync")
        #expect(AccountCopy.status(VaultSyncStatus(phase: .synced, pendingChanges: 2, refusedChanges: 2)) == "2 changes not saved to this vault")
        #expect(AccountCopy.status(VaultSyncStatus(phase: .synced, unreadableItems: 1)) == "1 item can't be read")
        // A refused change does not go out by itself, so nothing promises that it will.
        #expect(AccountCopy.status(VaultSyncStatus(phase: .offline, pendingChanges: 3, refusedChanges: 2)) == "Offline \u{2014} 1 change will sync later")
        #expect(AccountCopy.status(VaultSyncStatus(phase: .offline, pendingChanges: 2, refusedChanges: 2))
            == "Offline \u{2014} 2 changes not saved to this vault")
    }

    @Test func heldChangesSayWhatCanBeDone() {
        let vault = Vault(id: .random(), name: "Staging", kind: .shared)
        func held(_ reasons: [OrphanReason], lostAccess: Bool = false, canSend: Bool) -> OrphanedChanges {
            let changes = reasons.enumerated().map { OrphanedChange(id: .init(isKept: false, rowId: Int64($0.offset)), reason: $0.element, item: nil) }
            return OrphanedChanges(vault: vault, changes: changes, lostAccess: lostAccess, canSend: canSend)
        }
        #expect(HeldCopy.bannerTitle(held([.invalid], canSend: true)) == "1 change could not be saved to Staging")
        #expect(HeldCopy.sendTitle(held([.invalid, .limitExceeded], canSend: true)) == "Try again")
        #expect(HeldCopy.sendTitle(held([.invalid, .earlierAccess], canSend: true)) == "Send to Staging")
        #expect(HeldCopy.bannerMessage(held([.lostAccess], lostAccess: true, canSend: false)).contains("no longer have access"))
        #expect(HeldCopy.bannerMessage(held([.readOnly], canSend: false)).contains("only view"))
        #expect(!HeldCopy.bannerMessage(held([.readOnly], canSend: true)).contains("only view"))
    }

    @Test func splitsRecoveryKeyGroups() {
        #expect(AccountCopy.groups(of: "AAAA-BBBB-CCCC") == ["AAAA", "BBBB", "CCCC"])
    }
}
