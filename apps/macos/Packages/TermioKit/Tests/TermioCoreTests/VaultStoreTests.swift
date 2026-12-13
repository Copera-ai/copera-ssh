import Foundation
@testable import TermioCore
import Testing

@MainActor
struct VaultStoreTests {
    let personal = Fixture.vault("Vault Personal", kind: .personal)
    let shared = Fixture.vault("Vault Shared", kind: .shared)

    /// Shared vault listed first, so `start()` has to pick the personal one.
    private func makeStore(delay: Duration = .milliseconds(5)) async -> (VaultStore, InMemoryVaultRepository) {
        let repository = InMemoryVaultRepository(vaults: [shared, personal])
        let store = VaultStore(repository: repository, placeholder: Vault(id: .random(), name: "Placeholder", kind: .personal))
        store.saveDelay = delay
        await store.start()
        return (store, repository)
    }

    @Test func startSelectsPersonalVault() async {
        let (store, _) = await makeStore()
        #expect(store.vaults.map(\.id) == [shared.id, personal.id])
        #expect(store.currentVaultID == personal.id)
    }

    @Test func startSelectingExplicitVault() async {
        let repository = InMemoryVaultRepository(vaults: [shared, personal])
        let store = VaultStore(repository: repository, placeholder: personal)
        await store.start(selecting: shared.id)
        #expect(store.currentVaultID == shared.id)
    }

    @Test func updateAppliesOptimisticallyThenSaves() async throws {
        let (store, repository) = await makeStore()
        let host = Host(vaultID: personal.id, address: "web.example.com", label: "Web", tags: ["prod"])
        store.update(.host(host))
        #expect(store.snapshot.hosts[host.id]?.label == "Web")
        #expect(store.snapshot.tags == ["prod"])
        #expect(store.saveStatus[host.id] == .saving)
        #expect(try await repository.snapshot(of: personal.id).hosts[host.id] == nil)

        #expect(await eventually { store.saveStatus[host.id] == .saved })
        let stored = try await repository.snapshot(of: personal.id)
        #expect(stored.hosts[host.id]?.label == "Web")
    }

    @Test func rapidUpdatesSaveTheLastValue() async throws {
        let (store, repository) = await makeStore(delay: .milliseconds(30))
        var host = Host(vaultID: personal.id, address: "web.example.com", label: "W")
        for label in ["We", "Web", "Web One"] {
            host.label = label
            store.update(.host(host))
        }
        #expect(store.snapshot.hosts[host.id]?.label == "Web One")
        #expect(await eventually { store.saveStatus[host.id] == .saved })
        #expect(try await repository.snapshot(of: personal.id).hosts[host.id]?.label == "Web One")
    }

    @Test func updateIgnoresOtherVault() async {
        let (store, _) = await makeStore()
        let host = Host(vaultID: shared.id, address: "web.example.com")
        store.update(.host(host))
        #expect(store.snapshot.hosts[host.id] == nil)
        #expect(store.saveStatus[host.id] == nil)
    }

    @Test func updateRejectsGroupCycle() async {
        let (store, _) = await makeStore()
        var parent = HostGroup(vaultID: personal.id, name: "Parent")
        let child = HostGroup(vaultID: personal.id, name: "Child", parentID: parent.id)
        await store.save(.group(parent))
        await store.save(.group(child))
        parent.parentID = child.id
        store.update(.group(parent))
        #expect(store.lastError == "A group cannot be inside itself.")
        #expect(store.snapshot.groups[parent.id]?.parentID == nil)
    }

    @Test func failedSaveReportsAndReverts() async throws {
        let (store, repository) = await makeStore()
        let host = Host(vaultID: personal.id, address: "web.example.com", parentID: .random())
        await store.save(.host(host))
        #expect(store.lastError == "A referenced group or key is not in this vault.")
        #expect(store.saveStatus[host.id] == .idle)
        #expect(store.snapshot.hosts[host.id] == nil)
        #expect(try await repository.snapshot(of: personal.id).hosts.isEmpty)
    }

    @Test func switchVaultFlushesPendingSaves() async throws {
        let (store, repository) = await makeStore(delay: .seconds(60))
        let host = Host(vaultID: personal.id, address: "web.example.com")
        store.update(.host(host))
        await store.switchVault(to: shared.id)
        #expect(store.currentVaultID == shared.id)
        #expect(store.snapshot.hosts.isEmpty)
        #expect(store.saveStatus[host.id] == .saved)
        #expect(try await repository.snapshot(of: personal.id).hosts[host.id] != nil)
    }

    @Test func switchToMissingVaultReportsError() async {
        let (store, _) = await makeStore()
        await store.switchVault(to: .random())
        #expect(store.lastError != nil)
        #expect(store.currentVaultID == personal.id)
    }

    @Test func externalChangesReload() async throws {
        let (store, repository) = await makeStore()
        let host = Host(vaultID: personal.id, address: "web.example.com")
        try await repository.save(.host(host))
        #expect(await eventually { store.snapshot.hosts[host.id] != nil })
    }

    @Test func removeAndDuplicate() async throws {
        let (store, _) = await makeStore()
        let host = Host(vaultID: personal.id, address: "web.example.com", label: "Web")
        await store.save(.host(host))
        let copy = try #require(await store.duplicate(host.id))
        #expect(copy != host.id)
        #expect(store.snapshot.hosts.count == 2)
        await store.remove([host.id, copy])
        #expect(store.snapshot.hosts.isEmpty)
        #expect(await store.duplicate(.random()) == nil)
    }

    @Test func transferViaStore() async throws {
        let (store, repository) = await makeStore()
        let key = KeyItem(vaultID: personal.id, label: "Deploy Key", keyType: "ssh-ed25519")
        let host = Host(vaultID: personal.id, address: "web.example.com", keyID: key.id)
        await store.save(.key(key))
        await store.save(.host(host))
        await store.transfer([host.id], to: shared.id, mode: .move, keys: .copyKeys)
        #expect(store.lastError == nil)
        #expect(store.snapshot.hosts.isEmpty)
        let target = try await repository.snapshot(of: shared.id)
        let moved = try #require(target.hosts.values.first)
        #expect(moved.address == "web.example.com")
        #expect(moved.parentID == nil)
        #expect(moved.keyID.flatMap { target.keys[$0] }?.label == "Deploy Key")
    }

    @Test func transferFlushesPendingEdit() async throws {
        let (store, repository) = await makeStore(delay: .seconds(60))
        let host = Host(vaultID: personal.id, address: "web.example.com", label: "Edited")
        store.update(.host(host))
        await store.transfer([host.id], to: shared.id, mode: .copy, keys: .dropKeys)
        #expect(try await repository.snapshot(of: shared.id).hosts.values.first?.label == "Edited")
    }

    @Test func referencesKeys() async {
        let (store, _) = await makeStore()
        let key = KeyItem(vaultID: personal.id, label: "Deploy Key", keyType: "ssh-ed25519")
        let keyed = HostGroup(vaultID: personal.id, name: "Keyed", keyID: key.id)
        let plain = HostGroup(vaultID: personal.id, name: "Plain")
        let plainWithKeyedHost = HostGroup(vaultID: personal.id, name: "Plain Two")
        await store.save(.key(key))
        for group in [keyed, plain, plainWithKeyedHost] { await store.save(.group(group)) }
        let own = Host(vaultID: personal.id, address: "a.example.com", keyID: key.id)
        let inherited = Host(vaultID: personal.id, address: "b.example.com", parentID: keyed.id)
        let none = Host(vaultID: personal.id, address: "c.example.com", parentID: plain.id)
        let nested = Host(vaultID: personal.id, address: "d.example.com", keyID: key.id, parentID: plainWithKeyedHost.id)
        for host in [own, inherited, none, nested] { await store.save(.host(host)) }

        #expect(store.referencesKeys([own.id]))
        #expect(store.referencesKeys([inherited.id]))
        #expect(!store.referencesKeys([none.id]))
        #expect(store.referencesKeys([keyed.id]))
        #expect(!store.referencesKeys([plain.id]))
        #expect(store.referencesKeys([plainWithKeyedHost.id]))
        #expect(store.referencesKeys([none.id, own.id]))
        #expect(!store.referencesKeys([.random()]))
    }

    /// Regression: a group inherits its parent's key (transfer would copy it); a dangling key
    /// reference is not a reference.
    @Test func referencesKeysFollowsResolution() async {
        let (store, _) = await makeStore()
        let key = KeyItem(vaultID: personal.id, label: "Deploy Key", keyType: "ssh-ed25519")
        let doomed = KeyItem(vaultID: personal.id, label: "Old Key", keyType: "ssh-ed25519")
        let parent = HostGroup(vaultID: personal.id, name: "Parent", keyID: key.id)
        let child = HostGroup(vaultID: personal.id, name: "Child", parentID: parent.id)
        let dangling = HostGroup(vaultID: personal.id, name: "Dangling", keyID: doomed.id)
        await store.save(.key(key))
        await store.save(.key(doomed))
        for group in [parent, child, dangling] { await store.save(.group(group)) }
        await store.remove([doomed.id])
        #expect(store.lastError == nil)
        #expect(store.referencesKeys([child.id]))
        #expect(!store.referencesKeys([dangling.id]))
    }

    @Test func tagsViaStore() async {
        let (store, _) = await makeStore()
        let host = Host(vaultID: personal.id, address: "a.example.com", tags: ["prod"])
        await store.save(.host(host))
        await store.addTag("web")
        #expect(store.snapshot.tags == ["prod", "web"])
        await store.renameTag("prod", to: "production")
        #expect(store.snapshot.hosts[host.id]?.tags == ["production"])
        await store.deleteTag("production")
        #expect(store.snapshot.hosts[host.id]?.tags.isEmpty == true)
        #expect(store.snapshot.tags == ["web"])
    }

    @Test func describeErrors() {
        #expect(VaultStore.describe(VaultRepositoryError.vaultNotFound(.random())) == "That vault is not available.")
        #expect(VaultStore.describe(VaultRepositoryError.itemNotFound(.random())) == "That item no longer exists.")
        #expect(VaultStore.describe(VaultRepositoryError.cycle(.random())) == "A group cannot be inside itself.")
        #expect(VaultStore.describe(VaultRepositoryError.readOnly(.random())) == "You can only view this vault.")
    }
}
