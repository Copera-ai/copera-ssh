import Foundation
@testable import SyncKit
import TermioCore
import Testing

/// "Use without an account": vaults persist on this Mac, encrypted with a keychain key.
@Suite struct LocalVaultRepositoryTests {
    static func tempDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "termio-local-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    static let personal = Vault(id: VaultID("0123456789abcdef01234567")!, name: "Personal", kind: .personal) // swiftlint:disable:this force_unwrapping

    @Test func persistsAndReopensTheSameSnapshot() async throws {
        let directory = Self.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = InMemoryLocalVaultKeyStore()
        let marker = "LOCAL-MARKER-\(UUID().uuidString)"

        let first = try LocalVaultRepository(directory: directory, keyStore: keys, initialVaults: [Self.personal])
        let group = HostGroup(vaultID: Self.personal.id, name: "Servers")
        let key = KeyItem(vaultID: Self.personal.id, label: "deploy", keyType: "ssh-ed25519", privateKey: "\(marker)-key")
        let host = TermioCore.Host(
            vaultID: Self.personal.id, address: "db.example.com", password: marker, keyID: key.id, parentID: group.id, tags: ["prod"],
            extras: ["futureField": .string("kept")]
        )
        try await first.save(.group(group))
        try await first.save(.key(key))
        try await first.save(.host(host))
        try await first.addTag("unused-tag", in: Self.personal.id)
        let work = Vault(id: .random(), name: "Work", kind: .shared)
        try await first.addVault(work)
        let before = try await first.snapshot(of: Self.personal.id)

        let reopened = try LocalVaultRepository(directory: directory, keyStore: keys, initialVaults: [])
        #expect(await reopened.vaults().map(\.name) == ["Personal", "Work"])
        let after = try await reopened.snapshot(of: Self.personal.id)
        #expect(after.hosts[host.id]?.password == marker)
        #expect(after.hosts[host.id]?.extras["futureField"] == .string("kept"))
        #expect(after.keys[key.id]?.privateKey == key.privateKey)
        #expect(after.groups[group.id]?.name == "Servers")
        #expect(after.tags == before.tags)
        #expect(after.tags.contains("unused-tag"))

        // Encrypted at rest: neither item plaintext nor vault names are in the file.
        let file = try Data(contentsOf: directory.appending(path: SyncCache.localFileName))
        #expect(file.range(of: Data(marker.utf8)) == nil)
        #expect(file.range(of: Data("Work".utf8)) == nil)
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.appending(path: SyncCache.localFileName).path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)

        // Removal persists too.
        try await reopened.remove([host.id], in: Self.personal.id)
        let third = try LocalVaultRepository(directory: directory, keyStore: keys, initialVaults: [])
        #expect(try await third.snapshot(of: Self.personal.id).hosts[host.id] == nil)
    }

    @Test func missingOrWrongKeyIsATypedErrorAndKeepsTheData() async throws {
        let directory = Self.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = InMemoryLocalVaultKeyStore()
        let repository = try LocalVaultRepository(directory: directory, keyStore: keys, initialVaults: [Self.personal])
        try await repository.save(.host(TermioCore.Host(vaultID: Self.personal.id, address: "a.example.com")))

        #expect(throws: LocalVaultError.keyMissing) {
            try LocalVaultRepository(directory: directory, keyStore: InMemoryLocalVaultKeyStore(), initialVaults: [])
        }
        #expect(throws: LocalVaultError.keyMismatch) {
            try LocalVaultRepository(directory: directory, keyStore: InMemoryLocalVaultKeyStore(key: Data(repeating: 7, count: 32)), initialVaults: [])
        }
        // Nothing was wiped: the right key still opens it.
        let reopened = try LocalVaultRepository(directory: directory, keyStore: keys, initialVaults: [])
        #expect(try await reopened.snapshot(of: Self.personal.id).hosts.count == 1)
        #expect(LocalVaultError.keyMissing.errorDescription != nil)
        // "Start over" without opening it.
        try LocalVaultRepository.deleteStore(directory: directory, keyStore: InMemoryLocalVaultKeyStore())
        let fresh = try LocalVaultRepository(directory: directory, keyStore: InMemoryLocalVaultKeyStore(), initialVaults: [Self.personal])
        #expect(try await fresh.snapshot(of: Self.personal.id).hosts.isEmpty)
    }

    @Test func wipeDeletesTheFilesAndTheKey() async throws {
        let directory = Self.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = InMemoryLocalVaultKeyStore()
        let repository = try LocalVaultRepository(directory: directory, keyStore: keys, initialVaults: [Self.personal])
        try await repository.save(.host(TermioCore.Host(vaultID: Self.personal.id, address: "a.example.com")))
        try await repository.wipe()
        #expect(await repository.vaults().isEmpty)
        #expect(try keys.loadKey() == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: SyncCache.localFileName).path))
        // A new store starts fresh with a new key.
        let fresh = try LocalVaultRepository(directory: directory, keyStore: keys, initialVaults: [Self.personal])
        #expect(try await fresh.snapshot(of: Self.personal.id).hosts.isEmpty)
    }

    @Test func transferBetweenLocalVaults() async throws {
        let repository = try LocalVaultRepository(directory: nil, keyStore: InMemoryLocalVaultKeyStore(), initialVaults: [Self.personal])
        let work = Vault(id: .random(), name: "Work", kind: .shared)
        try await repository.addVault(work)
        let host = TermioCore.Host(vaultID: Self.personal.id, address: "move.example.com")
        try await repository.save(.host(host))
        let map = try await repository.transfer(TransferRequest(ids: [host.id], from: Self.personal.id, to: work.id, mode: .move))
        let newID = try #require(map[host.id])
        #expect(try await repository.snapshot(of: work.id).hosts[newID]?.address == "move.example.com")
        #expect(try await repository.snapshot(of: Self.personal.id).hosts.isEmpty)
    }
}
