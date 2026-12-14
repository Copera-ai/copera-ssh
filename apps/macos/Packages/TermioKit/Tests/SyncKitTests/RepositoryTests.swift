import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing

@Suite struct RepositoryTests {
    struct TwoDevices {
        let server: FakeServer
        let first: TestDevice
        let second: TestDevice
        let vault: Vault
    }

    /// One account with two unlocked devices.
    static func twoDevices(_ email: String) async throws -> TwoDevices {
        let server = FakeServer()
        let (first, recoveryKey) = try await Harness.account(server, email: email)
        let second = try await Harness.secondDevice(server, email: email, recoveryKey: recoveryKey)
        return TwoDevices(server: server, first: first, second: second, vault: try await first.vault())
    }

    @Test func everyKindIsSealedAndReachesTheSecondDevice() async throws {
        let setup = try await Self.twoDevices("kinds@example.com")
        let (server, first, second, vault) = (setup.server, setup.first, setup.second, setup.vault)
        let marker = "PLAINTEXT-MARKER-4417"
        let key = KeyItem(vaultID: vault.id, label: "Deploy key", keyType: "ssh-ed25519", privateKey: "\(marker)-private", publicKey: "pub")
        let group = HostGroup(vaultID: vault.id, name: "\(marker) group", username: "ops", keyID: key.id)
        let host = Host(vaultID: vault.id, address: "\(marker).example.com", password: marker, parentID: group.id, tags: ["prod"])
        let knownHost = KnownHost(vaultID: vault.id, hostPattern: "\(marker).example.com", keyType: "ssh-ed25519", publicKey: "AAAA")
        for item: VaultItem in [.key(key), .group(group), .host(host), .knownHost(knownHost)] { try await first.repo.save(item) }
        try await first.sync()

        let blobs = await server.allBlobs()
        #expect(blobs.count >= 5) // four items and the tag list
        #expect(!Harness.contains(blobs, marker: marker))
        #expect(!Harness.contains(blobs, marker: "prod"))
        #expect(try await first.repo.status(of: vault.id)?.pendingChanges == 0)

        try await second.sync()
        let snapshot = try await second.snapshot(vault.id)
        #expect(snapshot.keys[key.id]?.privateKey == "\(marker)-private")
        #expect(snapshot.groups[group.id]?.keyID == key.id)
        #expect(snapshot.hosts[host.id]?.password == marker)
        #expect(snapshot.hosts[host.id]?.parentID == group.id)
        #expect(snapshot.knownHosts[knownHost.id]?.publicKey == "AAAA")
        #expect(snapshot.tags == ["prod"])
    }

    @Test func pagingPullsEveryItem() async throws {
        let setup = try await Self.twoDevices("paging@example.com")
        let (server, first, second, vault) = (setup.server, setup.first, setup.second, setup.vault)
        await server.setPageLimit(2)
        let hosts = (0..<7).map { Host(vaultID: vault.id, address: "h\($0).example.com") }
        second.api.setOffline(true) // no SSE-driven pulls in between: one catch-up of 7 items
        for host in hosts { try await first.repo.save(.host(host)) }
        try await first.sync()
        second.api.setOffline(false)
        let before = second.api.callCount("changes")
        try await second.sync()
        #expect(second.api.callCount("changes") - before >= 4)
        #expect(Set(try await second.snapshot(vault.id).hosts.keys) == Set(hosts.map(\.id)))
    }

    @Test func offlineEditsQueueAndSyncLater() async throws {
        let setup = try await Self.twoDevices("offline@example.com")
        let (_, first, second, vault) = (setup.server, setup.first, setup.second, setup.vault)
        first.api.setOffline(true)
        let host = Host(vaultID: vault.id, address: "queued.example.com", label: "Queued")
        try await first.repo.save(.host(host))
        try await first.sync()
        let status = try #require(await first.repo.status(of: vault.id))
        #expect(status.pendingChanges == 1)
        #expect(status.phase == .offline)
        #expect(try await first.snapshot(vault.id).hosts[host.id]?.label == "Queued")

        first.api.setOffline(false)
        try await first.sync()
        #expect(try await first.repo.status(of: vault.id)?.pendingChanges == 0)
        #expect(try await first.repo.status(of: vault.id)?.phase == .synced)
        try await second.sync()
        #expect(try await second.snapshot(vault.id).hosts[host.id]?.label == "Queued")
    }

    @Test func removeTombstonesOnTheServer() async throws {
        let setup = try await Self.twoDevices("remove@example.com")
        let (server, first, second, vault) = (setup.server, setup.first, setup.second, setup.vault)
        let host = Host(vaultID: vault.id, address: "gone.example.com")
        try await first.repo.save(.host(host))
        try await first.sync()
        try await second.sync()
        try await second.repo.remove([host.id], in: vault.id)
        try await second.sync()
        let envelope = await server.items(of: vault.id.rawValue).first { $0.id == host.id.string }
        #expect(envelope?.deleted == true)
        #expect(envelope?.blob == nil)
        try await first.sync()
        #expect(try await first.snapshot(vault.id).hosts[host.id] == nil)
    }

    @Test func unknownFieldsAndKindsSurviveRoundTrips() async throws {
        let setup = try await Self.twoDevices("unknown@example.com")
        let (_, first, second, vault) = (setup.server, setup.first, setup.second, setup.vault)
        let host = Host(vaultID: vault.id, address: "future.example.com", extras: ["futureField": .object(["a": .number(1)])])
        let unknownId = ItemID.random()
        let document: [String: JSON] = ["kind": .string("snippet"), "body": .string("echo hi"), "v": .number(2)]
        try await first.repo.save(.host(host))
        try await first.repo.save(.unknown(id: unknownId, vaultID: vault.id, document: document))
        try await first.sync()

        try await second.sync()
        var edited = try #require(try await second.snapshot(vault.id).hosts[host.id])
        #expect(edited.extras["futureField"] == .object(["a": .number(1)]))
        edited.label = "Edited on second"
        try await second.repo.save(.host(edited))
        try await second.sync()

        try await first.sync()
        let snapshot = try await first.snapshot(vault.id)
        #expect(snapshot.hosts[host.id]?.label == "Edited on second")
        #expect(snapshot.hosts[host.id]?.extras["futureField"] == .object(["a": .number(1)]))
        #expect(snapshot.unknown[unknownId] == document)
    }

    @Test func tagsWithoutHostsSurviveANewSession() async throws {
        let server = FakeServer()
        let (device, _) = try await Harness.account(server, email: "tags@example.com")
        let vault = try await device.vault()
        try await device.repo.addTag("staging", in: vault.id)
        try await device.sync()
        #expect(try await device.snapshot(vault.id).tags == ["staging"])
        try await device.repo.stop()

        let relaunched = AccountSession(api: device.api, keyStore: device.keyStore, options: Harness.options)
        try await relaunched.restore()
        let repo = try #require(await relaunched.repository)
        await repo.syncNow()
        #expect(try await repo.snapshot(of: vault.id).tags == ["staging"])

        try await repo.renameTag("staging", to: "stage", in: vault.id)
        await repo.syncNow()
        #expect(try await repo.snapshot(of: vault.id).tags == ["stage"])
        try await repo.deleteTag("stage", in: vault.id)
        await repo.syncNow()
        #expect(try await repo.snapshot(of: vault.id).tags.isEmpty)
    }

    @Test func moveWritesTheDestinationBeforeTombstoningTheSource() async throws {
        let server = FakeServer()
        let (device, _) = try await Harness.account(server, email: "move@example.com")
        let personal = try await device.vault()
        let team = try await device.repo.createSharedVault(name: "Team")
        let host = Host(vaultID: personal.id, address: "move.example.com", label: "Mover")
        try await device.repo.save(.host(host))
        try await device.sync()

        let idMap = try await device.repo.transfer(TransferRequest(ids: [host.id], from: personal.id, to: team.id, mode: .move))
        let newId = try #require(idMap[host.id])
        try await device.sync()
        #expect(try await device.snapshot(personal.id).hosts[host.id] == nil)
        #expect(try await device.snapshot(team.id).hosts[newId]?.label == "Mover")

        let writes = await server.writes()
        let destination = try #require(writes.firstIndex { $0.vaultId == team.id.rawValue && $0.itemId == newId.string })
        let tombstone = try #require(writes.firstIndex { $0.itemId == host.id.string && $0.deleted })
        #expect(destination < tombstone)
    }

    @Test func membersAndRolesAreOwnerChecked() async throws {
        let server = FakeServer()
        let (device, _) = try await Harness.account(server, email: "owner@example.com")
        let (_, otherId) = try await SharedSetup.person(server, "other@example.com")
        let personal = try await device.vault()
        await #expect(throws: FakeServer.fail(400, .personalVault)) {
            try await device.repo.addAccess(.user, id: otherId, role: .editor, to: personal.id)
        }
        let team = try await device.repo.createSharedVault(name: "Team")
        let members = try await device.repo.members(of: team.id)
        #expect(members.map(\.keyStatus) == [.me])
        #expect(try await device.repo.info(of: team.id)?.me.role == .owner)
    }
}
