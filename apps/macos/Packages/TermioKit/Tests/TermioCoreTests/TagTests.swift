import Foundation
@testable import TermioCore
import Testing

struct TagTests {
    let vault = Fixture.vault()

    private func makeRepository() -> InMemoryVaultRepository { InMemoryVaultRepository(vaults: [vault]) }

    private func tags(_ repository: InMemoryVaultRepository) async throws -> [String] {
        try await repository.snapshot(of: vault.id).tags
    }

    @Test func hostSaveRegistersTags() async throws {
        let repository = makeRepository()
        try await repository.save(.host(Host(vaultID: vault.id, address: "a.example.com", tags: ["web", "Prod"])))
        try await repository.save(.host(Host(vaultID: vault.id, address: "b.example.com", tags: ["db", "web"])))
        #expect(try await tags(repository) == ["db", "Prod", "web"])
    }

    /// Regression: host tags are trimmed, blanks dropped and deduped, matching the tag list.
    @Test func hostTagsAreTrimmedOnSave() async throws {
        let repository = makeRepository()
        let host = Host(vaultID: vault.id, address: "a.example.com", tags: [" prod ", "", "   ", "prod", "web "])
        try await repository.save(.host(host))
        let snapshot = try await repository.snapshot(of: vault.id)
        #expect(snapshot.hosts[host.id]?.tags == ["prod", "web"])
        #expect(snapshot.tags == ["prod", "web"])
        #expect(HostQuery.listing(snapshot, location: nil, tag: "prod").hosts.map(\.id) == [host.id])
    }

    @Test func tagSurvivesRemovingLastHost() async throws {
        let repository = makeRepository()
        let host = Host(vaultID: vault.id, address: "a.example.com", tags: ["prod"])
        try await repository.save(.host(host))
        try await repository.remove([host.id], in: vault.id)
        #expect(try await tags(repository) == ["prod"])
    }

    @Test func tagSurvivesBeingRemovedFromHost() async throws {
        let repository = makeRepository()
        var host = Host(vaultID: vault.id, address: "a.example.com", tags: ["prod"])
        try await repository.save(.host(host))
        host.tags = []
        try await repository.save(.host(host))
        #expect(try await tags(repository) == ["prod"])
    }

    @Test func addTagTrimsSortsAndIgnoresBlank() async throws {
        let repository = makeRepository()
        try await repository.addTag("  zeta ", in: vault.id)
        try await repository.addTag("Alpha", in: vault.id)
        try await repository.addTag("   ", in: vault.id)
        try await repository.addTag("zeta", in: vault.id)
        #expect(try await tags(repository) == ["Alpha", "zeta"])
    }

    @Test func renameUpdatesHostsAndList() async throws {
        let repository = makeRepository()
        let host = Host(vaultID: vault.id, address: "a.example.com", tags: ["prod", "web"])
        let untouched = Host(vaultID: vault.id, address: "b.example.com", tags: ["web"])
        try await repository.save(.host(host))
        try await repository.save(.host(untouched))
        try await repository.renameTag("prod", to: " production ", in: vault.id)
        let snapshot = try await repository.snapshot(of: vault.id)
        #expect(snapshot.hosts[host.id]?.tags == ["production", "web"])
        #expect(snapshot.hosts[untouched.id]?.tags == ["web"])
        #expect(snapshot.tags == ["production", "web"])
    }

    @Test func renameMergesDuplicates() async throws {
        let repository = makeRepository()
        let host = Host(vaultID: vault.id, address: "a.example.com", tags: ["prod", "web", "live"])
        try await repository.save(.host(host))
        try await repository.renameTag("prod", to: "live", in: vault.id)
        let snapshot = try await repository.snapshot(of: vault.id)
        #expect(snapshot.hosts[host.id]?.tags == ["live", "web"])
        #expect(snapshot.tags == ["live", "web"])
    }

    @Test func renameToBlankOrSameIsNoOp() async throws {
        let repository = makeRepository()
        let host = Host(vaultID: vault.id, address: "a.example.com", tags: ["prod"])
        try await repository.save(.host(host))
        try await repository.renameTag("prod", to: "   ", in: vault.id)
        try await repository.renameTag("prod", to: "prod", in: vault.id)
        let snapshot = try await repository.snapshot(of: vault.id)
        #expect(snapshot.hosts[host.id]?.tags == ["prod"])
        #expect(snapshot.tags == ["prod"])
    }

    @Test func renameUnusedTag() async throws {
        let repository = makeRepository()
        try await repository.addTag("old", in: vault.id)
        try await repository.renameTag("old", to: "new", in: vault.id)
        #expect(try await tags(repository) == ["new"])
    }

    @Test func deleteRemovesFromHostsAndList() async throws {
        let repository = makeRepository()
        let host = Host(vaultID: vault.id, address: "a.example.com", tags: ["prod", "web"])
        try await repository.save(.host(host))
        try await repository.deleteTag("prod", in: vault.id)
        let snapshot = try await repository.snapshot(of: vault.id)
        #expect(snapshot.hosts[host.id]?.tags == ["web"])
        #expect(snapshot.tags == ["web"])
    }

    @Test func tagOperationsOnMissingVaultThrow() async {
        let repository = makeRepository()
        let missing = VaultID.random()
        await #expect(throws: VaultRepositoryError.vaultNotFound(missing)) { try await repository.addTag("x", in: missing) }
        await #expect(throws: VaultRepositoryError.vaultNotFound(missing)) { try await repository.renameTag("x", to: "y", in: missing) }
        await #expect(throws: VaultRepositoryError.vaultNotFound(missing)) { try await repository.deleteTag("x", in: missing) }
    }
}
