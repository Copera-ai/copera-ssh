import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing

/// Two devices of one account editing the same item. The second one is offline while it edits, so
/// its next sync pulls the other edit and rebases its pending entry; ``pushMeetsAVersionConflict()``
/// covers the push-time `409 VERSION_CONFLICT` → pull → rebase → retry path.
@Suite struct ConflictTests {
    struct Setup {
        let server: FakeServer
        let first: TestDevice
        let second: TestDevice
        let vault: Vault
        let host: Host
    }

    static func setUp(_ email: String) async throws -> Setup {
        let pair = try await RepositoryTests.twoDevices(email)
        let (server, first, second, vault) = (pair.server, pair.first, pair.second, pair.vault)
        let host = Host(vaultID: vault.id, address: "conflict.example.com", label: "Original", port: 22, username: "root")
        try await first.repo.save(.host(host))
        try await first.sync()
        try await second.sync()
        #expect(try await second.snapshot(vault.id).hosts[host.id] != nil)
        return Setup(server: server, first: first, second: second, vault: vault, host: host)
    }

    func edit(_ device: TestDevice, _ setup: Setup, _ change: (inout Host) -> Void) async throws {
        var host = try #require(try await device.snapshot(setup.vault.id).hosts[setup.host.id])
        change(&host)
        try await device.repo.save(.host(host))
    }

    @Test func differentFieldsBothSurvive() async throws {
        let setup = try await Self.setUp("fields@example.com")
        setup.second.api.setOffline(true)
        try await edit(setup.second, setup) { $0.username = "deploy" }
        try await edit(setup.first, setup) { $0.port = 2222 }
        try await setup.first.sync()

        setup.second.api.setOffline(false)
        try await setup.second.sync()
        try await setup.first.sync()
        for device in [setup.first, setup.second] {
            let host = try #require(try await device.snapshot(setup.vault.id).hosts[setup.host.id])
            #expect(host.port == 2222)
            #expect(host.username == "deploy")
            #expect(host.label == "Original")
            #expect(try await device.repo.status(of: setup.vault.id)?.pendingChanges == 0)
        }
        let envelope = await setup.server.items(of: setup.vault.id.rawValue).first { $0.id == setup.host.id.string }
        #expect(envelope?.rev == 3) // create, first's edit, second's rebased edit
    }

    @Test func sameFieldLastPusherWins() async throws {
        let setup = try await Self.setUp("same@example.com")
        setup.second.api.setOffline(true)
        try await edit(setup.second, setup) { $0.label = "From second" }
        try await edit(setup.first, setup) { $0.label = "From first" }
        try await setup.first.sync()

        setup.second.api.setOffline(false)
        try await setup.second.sync()
        try await setup.first.sync()
        #expect(try await setup.first.snapshot(setup.vault.id).hosts[setup.host.id]?.label == "From second")
        #expect(try await setup.second.snapshot(setup.vault.id).hosts[setup.host.id]?.label == "From second")
    }

    @Test func localDeleteBeatsARemoteEdit() async throws {
        let setup = try await Self.setUp("delete-edit@example.com")
        setup.second.api.setOffline(true)
        try await setup.second.repo.remove([setup.host.id], in: setup.vault.id)
        try await edit(setup.first, setup) { $0.label = "Edited remotely" }
        try await setup.first.sync()

        setup.second.api.setOffline(false)
        try await setup.second.sync()
        try await setup.first.sync()
        #expect(try await setup.first.snapshot(setup.vault.id).hosts[setup.host.id] == nil)
        #expect(try await setup.second.snapshot(setup.vault.id).hosts[setup.host.id] == nil)
        let envelope = await setup.server.items(of: setup.vault.id.rawValue).first { $0.id == setup.host.id.string }
        #expect(envelope?.deleted == true)
    }

    @Test func localEditRevivesARemoteDelete() async throws {
        let setup = try await Self.setUp("edit-delete@example.com")
        setup.second.api.setOffline(true)
        try await edit(setup.second, setup) { $0.comment = "Still needed" }
        try await setup.first.repo.remove([setup.host.id], in: setup.vault.id)
        try await setup.first.sync()

        setup.second.api.setOffline(false)
        try await setup.second.sync()
        try await setup.first.sync()
        let revived = try await setup.first.snapshot(setup.vault.id).hosts[setup.host.id]
        #expect(revived?.comment == "Still needed")
        #expect(revived?.label == "Original")
    }

    @Test func editsWhilePushingAreKept() async throws {
        let setup = try await Self.setUp("coalesce@example.com")
        setup.first.api.setOffline(true)
        for port in 1...3 { try await edit(setup.first, setup) { $0.port = 3000 + port } }
        #expect(try await setup.first.repo.status(of: setup.vault.id)?.pendingChanges == 1)
        setup.first.api.setOffline(false)
        try await setup.first.sync()
        try await setup.second.sync()
        #expect(try await setup.second.snapshot(setup.vault.id).hosts[setup.host.id]?.port == 3003)
    }

    @Test func pushMeetsAVersionConflict() async throws {
        let setup = try await Self.setUp("push409@example.com")
        setup.second.api.setEventsMuted(true) // second does not hear about first's write
        try await edit(setup.first, setup) { $0.port = 2200 }
        try await setup.first.sync()
        let conflictsBefore = await setup.server.versionConflicts
        try await edit(setup.second, setup) { $0.username = "pushed" } // pushes with the stale baseRev
        let repo = try await setup.second.repo
        while let loop = await repo.engine.loop { await loop.value } // the push-only round, no refresh first
        #expect(await setup.server.versionConflicts > conflictsBefore)
        setup.second.api.setEventsMuted(false)
        try await setup.first.sync()
        for device in [setup.first, setup.second] {
            let host = try #require(try await device.snapshot(setup.vault.id).hosts[setup.host.id])
            #expect(host.port == 2200)
            #expect(host.username == "pushed")
        }
    }
}
