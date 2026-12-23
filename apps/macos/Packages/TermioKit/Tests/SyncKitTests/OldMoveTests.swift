import APIKit
import Foundation
import GRDB
@testable import SyncKit
import TermioCore
import Testing

/// A move queued with the schema before "v3", which stored a delete and a new item and not that they
/// belong together: the source still goes only once the destination has the copy.
@Suite struct OldMoveTests {
    private struct Story {
        let server: FakeServer
        let device: TestDevice
        let source: Vault
        let destination: Vault
        let hosts: [Host]
        let directory: URL
    }

    /// Moves the first host offline, deletes the second one, and restarts with the old cache.
    private func moved(
        _ email: String, isEdited: Bool = false, refusal: APIErrorCode? = nil, _ change: (Database, Vault) throws -> Void = { _, _ in }
    ) async throws -> Story {
        let (options, directory) = Harness.onDisk()
        let server = FakeServer()
        let (device, _) = try await Harness.account(server, email: email, options: options)
        let destination = try await device.repo.createSharedVault(name: "Destination")
        let source = try await device.vault()
        let hosts = ["moved", "deleted"].map { Host(vaultID: source.id, address: "\($0).example.com", label: "Before \($0)") }
        for host in hosts { try await device.repo.save(.host(host)) }
        try await device.sync()
        device.api.setOffline(true)
        if isEdited { try await device.edit(hosts[0]) { $0.label = "Edited" } }
        _ = try await device.repo.transfer(TransferRequest(ids: [hosts[0].id], from: source.id, to: destination.id, mode: .move))
        try await device.repo.remove([hosts[1].id], in: source.id)
        try await device.repo.stop()
        try CacheMigrationTests.writeOldCache(in: directory) { try change($0, destination) }
        if let refusal { await server.setWriteRefusal(FakeServer.fail(413, refusal), in: destination.id.rawValue) }
        device.api.setOffline(false)
        let relaunched = try await TestDevice(
            api: device.api, keyStore: device.keyStore,
            session: AccountSession(api: device.api, keyStore: device.keyStore, options: options)
        ).relaunched(options)
        try await relaunched.sync()
        try await relaunched.sync()
        return Story(
            server: server, device: relaunched, source: source, destination: destination, hosts: hosts, directory: directory
        )
    }

    private func isDeleted(_ host: Host, on server: FakeServer) async -> Bool? {
        await server.vaultState(host.vaultID.rawValue)?.items[host.id.string]?.deleted
    }

    @Test(arguments: [false, true]) func aRefusedCopyLeavesTheSource(isEdited: Bool) async throws {
        let story = try await moved("old-move-refused@example.com", isEdited: isEdited, refusal: .limitExceeded)
        defer { try? FileManager.default.removeItem(at: story.directory) }
        #expect(await isDeleted(story.hosts[0], on: story.server) == false)
        #expect(await isDeleted(story.hosts[1], on: story.server) == true) // Only deleted, not moved.
        #expect(try await story.device.snapshot(story.source.id).hosts[story.hosts[0].id]?.label == "Before moved")
        #expect(try await story.device.repo.orphanedChanges().first?.vault.id == story.destination.id)
    }

    @Test(arguments: [false, true]) func anAcceptedCopyTakesThePlaceOfTheSource(isEdited: Bool) async throws {
        let story = try await moved("old-move-accepted@example.com", isEdited: isEdited)
        defer { try? FileManager.default.removeItem(at: story.directory) }
        for host in story.hosts { #expect(await isDeleted(host, on: story.server) == true) }
        #expect(try await story.device.snapshot(story.destination.id).hosts.values.map(\.label) == [isEdited ? "Edited" : "Before moved"])
        #expect(try await story.device.repo.status(of: story.source.id)?.isFullySynced == true)
    }

    @Test(arguments: ["limitExceeded", "noAccess"]) func aCopyRefusedBeforeLeavesTheSource(state: String) async throws {
        let story = try await moved("old-move-before@example.com") { db, destination in
            try db.execute(sql: "UPDATE outbox SET state = ? WHERE vaultId = ?", arguments: [state, destination.id.rawValue])
        }
        defer { try? FileManager.default.removeItem(at: story.directory) }
        #expect(await isDeleted(story.hosts[0], on: story.server) == false)
        #expect(await isDeleted(story.hosts[1], on: story.server) == true)
        #expect(try await story.device.snapshot(story.source.id).hosts.keys.map(\.self) == [story.hosts[0].id])
        #expect(try await story.device.repo.status(of: story.source.id)?.isFullySynced == true)
        #expect(try await story.device.repo.orphanedChanges().first?.changes.count == 1)
    }

    /// The copy does not open, so what it is a copy of is not known.
    @Test func inDoubtNothingIsDeleted() async throws {
        let story = try await moved("old-move-doubt@example.com") { db, destination in
            try db.execute(sql: "UPDATE outbox SET blob = ? WHERE vaultId = ?", arguments: [Data(repeating: 1, count: 80), destination.id.rawValue])
        }
        defer { try? FileManager.default.removeItem(at: story.directory) }
        for host in story.hosts { #expect(await isDeleted(host, on: story.server) == false) }
    }
}
