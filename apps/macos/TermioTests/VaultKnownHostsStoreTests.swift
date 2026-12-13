import SSHTransport
import TermioCore
import Testing

@Suite struct VaultKnownHostsStoreTests {
    private func setUp() async -> (InMemoryVaultRepository, Vault, Vault) {
        let personal = Vault(id: .random(), name: "Personal", kind: .personal)
        let shared = Vault(id: .random(), name: "Team", kind: .shared)
        let repository = InMemoryVaultRepository(vaults: [personal, shared])
        return (repository, personal, shared)
    }

    private let entry = KnownHostEntry(host: "192.0.2.55", port: 2222, keyType: "ssh-ed25519", publicKey: "AAAAC3NzaC1lZDI1NTE5AAAAIA")

    @Test func savesIntoRoutedVaultWithoutDuplicates() async throws {
        let (repository, personal, shared) = await setUp()
        let store = VaultKnownHostsStore(repository: repository) { personal.id }
        await store.route(host: "192.0.2.55", port: 2222, to: shared.id)
        try await store.save([entry])
        try await store.save([entry])
        #expect(try await repository.snapshot(of: shared.id).knownHosts.count == 1)
        #expect(try await repository.snapshot(of: personal.id).knownHosts.isEmpty)
        let item = try #require(try await repository.snapshot(of: shared.id).knownHosts.values.first)
        #expect(item.hostPattern == "192.0.2.55")
        #expect(item.port == 2222)
    }

    @Test func fallsBackToCurrentVault() async throws {
        let (repository, personal, _) = await setUp()
        let store = VaultKnownHostsStore(repository: repository) { personal.id }
        try await store.save([entry])
        #expect(try await repository.snapshot(of: personal.id).knownHosts.count == 1)
    }

    @Test func entriesSpanVaultsAndRemoveClearsAll() async throws {
        let (repository, personal, shared) = await setUp()
        try await repository.save(.knownHost(KnownHost(vaultID: personal.id, hostPattern: "192.0.2.55", port: 2222,
                                                       keyType: "ssh-ed25519", publicKey: entry.publicKey)))
        try await repository.save(.knownHost(KnownHost(vaultID: shared.id, hostPattern: "192.0.2.55", port: 2222,
                                                       keyType: "ssh-rsa", publicKey: "AAAAB3NzaC1yc2E")))
        try await repository.save(.knownHost(KnownHost(vaultID: shared.id, hostPattern: "192.0.2.55", port: 22,
                                                       keyType: "ssh-rsa", publicKey: "AAAAB3NzaC1yc2E")))
        let store = VaultKnownHostsStore(repository: repository) { nil }
        let found = await store.entries(host: "192.0.2.55", port: 2222)
        #expect(Set(found.map(\.keyType)) == ["ssh-ed25519", "ssh-rsa"])

        try await store.remove(host: "192.0.2.55", port: 2222, keyType: "ssh-rsa")
        #expect(await store.entries(host: "192.0.2.55", port: 2222).map(\.keyType) == ["ssh-ed25519"])
        try await store.remove(host: "192.0.2.55", port: 2222, keyType: nil)
        #expect(await store.entries(host: "192.0.2.55", port: 2222).isEmpty)
        #expect(await store.entries(host: "192.0.2.55", port: 22).count == 1)
    }
}
