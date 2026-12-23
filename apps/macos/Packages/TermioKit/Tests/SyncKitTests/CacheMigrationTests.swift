import APIKit
import Foundation
import GRDB
@testable import SyncKit
import TermioCore
import Testing

/// A cache written with the schema before "v3" opens with everything it held: nothing the server
/// does not have is lost, and the vaults are complete after one sync.
@Suite struct CacheMigrationTests {
    /// Moves the rows of a stopped device's cache into a new file with the schema up to "v2".
    static func writeOldCache(in directory: URL, _ change: (Database) throws -> Void) throws {
        let current = try SyncCache(directory: directory)
        let columns = [
            "meta": "key, value",
            "vaults": "id, info, cursor, localMaxKeyVersion, removed, position",
            "grants": "vaultId, keyVersion, grant",
            "items": "vaultId, itemId, rev, seq, keyVersion, blob, deleted",
            "outbox": "id, vaultId, itemId, baseRev, keyVersion, blob, deleted, edits, state, attempts",
            "pins": "vaultId, subjectId, kind, pin"
        ]
        let rows = try current.read { db in try columns.map { ($0.key, $0.value, try Row.fetchAll(db, sql: "SELECT \($0.value) FROM \($0.key)")) } }
        SyncCache.deleteFiles(in: directory)
        let old = try DatabaseQueue(path: directory.appending(path: SyncCache.syncFileName).path)
        try SyncCache.migrator.migrate(old, upTo: "v2")
        try old.write { db in
            for (table, names, rows) in rows {
                let marks = names.split(separator: ",").map { _ in "?" }.joined(separator: ",")
                for row in rows {
                    try db.execute(sql: "INSERT INTO \(table) (\(names)) VALUES (\(marks))", arguments: StatementArguments(row.databaseValues))
                }
            }
            try change(db)
        }
        try old.close()
    }

    @Test func aCacheOfTheOldSchemaKeepsVaultsAndUnsentChanges() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "synckit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var options = Harness.options
        options.cacheDirectory = directory
        let setup = try await SharedSetup.make("migrate")
        let lostVault = try await setup.owner.repo.createSharedVault(name: "Lost")
        let hosts = ["pending", "refused", "stale", "synced"].map { Host(vaultID: setup.vault.id, address: "\($0).example.com", label: "Before") }
        for host in hosts { try await setup.owner.repo.save(.host(host)) }
        let lostHost = Host(vaultID: lostVault.id, address: "lost.example.com", label: "Before")
        try await setup.owner.repo.save(.host(lostHost))
        try await setup.owner.sync()
        let (member, _) = try await Harness.account(setup.server, email: "migrate-m@example.com", options: options)
        let memberId = try #require(await member.api.memberId())
        for vault in [setup.vault.id, lostVault.id] {
            try await setup.owner.repo.addAccess(.user, id: memberId, role: .editor, to: vault)
        }
        try await member.sync()
        member.api.setOffline(true)
        for host in hosts.prefix(3) + [lostHost] {
            var edited = host
            edited.label = "Mine"
            try await member.repo.save(.host(edited))
        }
        let created = Host(vaultID: setup.vault.id, address: "created.example.com")
        try await member.repo.save(.host(created))
        try await member.repo.stop()

        let (pending, refused, stale) = (hosts[0], hosts[1], hosts[2])
        try Self.writeOldCache(in: directory) { db in
            try db.execute(sql: "UPDATE outbox SET state = 'rejected' WHERE itemId = ?", arguments: [refused.id.string])
            // An item written elsewhere since, below a change that was refused before.
            try db.execute(sql: "UPDATE outbox SET state = 'readOnly' WHERE itemId = ?", arguments: [stale.id.string])
            try db.execute(sql: "UPDATE items SET rev = rev + 1 WHERE itemId = ?", arguments: [stale.id.string])
            try db.execute(sql: "UPDATE outbox SET state = 'noAccess' WHERE vaultId = ?", arguments: [lostVault.id.rawValue])
            try db.execute(sql: "UPDATE vaults SET removed = 1 WHERE id = ?", arguments: [lostVault.id.rawValue])
            try db.execute(sql: "DELETE FROM items WHERE vaultId = ?", arguments: [lostVault.id.rawValue])
        }
        try await setup.owner.repo.removeAccess(.user, id: memberId, from: lostVault.id)

        // Offline first: everything is there.
        let relaunched = AccountSession(api: member.api, keyStore: member.keyStore, options: options)
        try await relaunched.restore()
        #expect(await relaunched.state == .ready)
        #expect(await relaunched.unsyncedChangeCount() == 5)
        let repo = try #require(await relaunched.repository)
        let snapshot = try await repo.snapshot(of: setup.vault.id)
        #expect(snapshot.hosts.count == 5)
        #expect(snapshot.hosts[pending.id]?.label == "Mine" && snapshot.hosts[refused.id]?.label == "Mine")
        let orphans = await repo.orphanedChanges()
        let lost = try #require(orphans.first { $0.vault.id == lostVault.id })
        #expect(lost.lostAccess && lost.vault.name == "Lost" && lost.changes.count == 1)
        guard case let .host(shown)? = lost.items.first else { return #expect(Bool(false), "the kept change does not open") }
        #expect(shown.address == lostHost.address && shown.label == "Mine")
        let held = try #require(orphans.first { $0.vault.id == setup.vault.id })
        #expect(Set(held.changes.map(\.reason)) == [.invalid, .earlierAccess])
        #expect(held.changes.first { $0.item?.id == stale.id }?.hasChangedSince == true)

        // Online: what waited goes out, the rest goes on waiting.
        member.api.setOffline(false)
        await repo.syncNow()
        try await setup.owner.sync()
        let server = try await setup.owner.snapshot(setup.vault.id).hosts
        #expect(server[pending.id]?.label == "Mine" && server[created.id] != nil)
        #expect(server[refused.id]?.label == "Before" && server[stale.id]?.label == "Before")
        #expect(await relaunched.unsyncedChangeCount() == 3)
        #expect(await repo.status(of: setup.vault.id)?.phase == .synced)
        #expect(try await repo.cache.read { try $0.highestKeyVersion(vaultId: setup.vaultId) } == 1)
        let personal = try #require(await repo.vaults().first { $0.kind == .personal })
        try await repo.copyOrphanedChanges(of: lostVault.id, to: personal.id, changes: repo.shownChanges(of: lostVault.id))
        #expect(try await repo.snapshot(of: personal.id).hosts.values.map(\.label) == ["Mine"])
    }

    @Test func changesRefusedOrWaitingInTheOldSchemaCanBeSent() async throws {
        let (options, directory) = Harness.onDisk()
        defer { try? FileManager.default.removeItem(at: directory) }
        let setup = try await SharedSetup.make("migrate-send")
        let names = ["refused", "viewer", "refused-behind", "waiting-behind"]
        let hosts = names.map { Host(vaultID: setup.vault.id, address: "\($0).example.com", label: "Before", port: 22) }
        for host in hosts { try await setup.owner.repo.save(.host(host)) }
        try await setup.owner.sync()
        let (member, _) = try await Harness.account(setup.server, email: "migrate-send-m@example.com", options: options)
        let memberId = try #require(await member.api.memberId())
        try await setup.owner.repo.addAccess(.user, id: memberId, role: .editor, to: setup.vault.id)
        try await member.sync()
        member.api.setOffline(true)
        for host in hosts { try await member.edit(host) { $0.label = "Mine" } }
        try await member.repo.stop()
        for host in hosts.suffix(2) { try await setup.owner.edit(host) { $0.port = 2200 } }
        try await setup.owner.sync()
        let newer = await setup.server.items(of: setup.vaultId).filter { item in hosts.suffix(2).contains { $0.id.string == item.id } }
        #expect(newer.map(\.rev) == [2, 2])
        try Self.writeOldCache(in: directory) { db in
            for (host, state) in zip(hosts, ["rejected", "readOnly", "readOnly", "pending"]) {
                try db.execute(sql: "UPDATE outbox SET state = ? WHERE itemId = ?", arguments: [state, host.id.string])
            }
            for item in newer { // The old schema has the newer version, and no trace of the one the change was made on.
                try db.execute(
                    sql: "UPDATE items SET rev = ?, seq = ?, keyVersion = ?, blob = ? WHERE itemId = ?",
                    arguments: [item.rev, item.seq, item.keyVersion, item.blob.flatMap { Data(base64URL: $0) }, item.id]
                )
            }
        }

        member.api.setOffline(false)
        let relaunched = try await TestDevice(
            api: member.api, keyStore: member.keyStore, session: AccountSession(api: member.api, keyStore: member.keyStore, options: options)
        ).relaunched(options)
        try await relaunched.sync()
        let changes = try #require(try await relaunched.repo.orphanedChanges().first?.changes)
        #expect(changes.count == 4)
        let behind = changes.filter(\.hasChangedSince)
        #expect(Set(behind.compactMap { $0.item?.id }) == Set(hosts.suffix(2).map(\.id)))

        try await relaunched.repo.sendOrphanedChanges(of: setup.vault.id)
        try await relaunched.sync()
        try await setup.owner.sync()
        var server = try await setup.owner.snapshot(setup.vault.id).hosts
        #expect(hosts.map { server[$0.id]?.label } == ["Mine", "Mine", "Before", "Before"])
        #expect(try await relaunched.repo.orphanedChanges().first?.changes.count == 2)
        try await relaunched.repo.sendOrphanedChanges(of: setup.vault.id, replacing: Set(behind.map(\.id)))
        try await relaunched.sync()
        try await setup.owner.sync()
        server = try await setup.owner.snapshot(setup.vault.id).hosts
        #expect(hosts.map { server[$0.id]?.label } == ["Mine", "Mine", "Mine", "Mine"])
        #expect(try await relaunched.repo.status(of: setup.vault.id)?.isFullySynced == true)
    }

    @Test func aGrantOfTheOldSchemaRemembersThePinItOpenedWith() async throws {
        let (options, directory) = Harness.onDisk()
        defer { try? FileManager.default.removeItem(at: directory) }
        let setup = try await SharedSetup.make("migrate-pin")
        _ = try await setup.save("migrate-pin.example.com", on: setup.owner)
        let (member, _) = try await Harness.account(setup.server, email: "migrate-pin-m@example.com", options: options)
        try await setup.owner.repo.addAccess(.user, id: #require(await member.api.memberId()), role: .editor, to: setup.vault.id)
        try await member.sync()
        try await member.repo.stop()
        try Self.writeOldCache(in: directory) { _ in }

        member.api.setOffline(true)
        let first = try await TestDevice(
            api: member.api, keyStore: member.keyStore, session: AccountSession(api: member.api, keyStore: member.keyStore, options: options)
        ).relaunched(options)
        #expect(try await first.snapshot(setup.vault.id).hosts.count == 1)
        try await first.repo.forgetSecurityKey(of: setup.ownerId, in: setup.vault.id)
        let second = try await first.relaunched(options)
        #expect(try await second.snapshot(setup.vault.id).hosts.count == 1)
    }

    @Test func itemsThatWereLeftOutAreFoundAfterTheMigration() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "synckit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var options = Harness.options
        options.cacheDirectory = directory
        let (device, _) = try await Harness.account(FakeServer(), email: "migrate-junk@example.com", options: options)
        let vault = try await device.vault()
        let junk = ItemID.random().string
        _ = try await device.api.putItem(
            vaultId: vault.id.rawValue, itemId: junk, APIPutItemRequest(baseRev: 0, keyVersion: 1, blob: FakeServer.unopenableBlob())
        )
        try await device.sync()
        try await device.repo.stop()
        try Self.writeOldCache(in: directory) { try $0.execute(sql: "DELETE FROM items WHERE itemId = ?", arguments: [junk]) }

        let relaunched = AccountSession(api: device.api, keyStore: device.keyStore, options: options)
        try await relaunched.restore()
        let repo = try #require(await relaunched.repository)
        await repo.syncNow()
        #expect(await repo.status(of: vault.id)?.unreadableItems == 1)
    }

    @Test func aLocalStoreOfTheOldSchemaOpens() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "synckit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let keyStore = InMemoryLocalVaultKeyStore()
        let first = try LocalVaultRepository(directory: directory, keyStore: keyStore)
        let vault = try #require(await first.vaults().first)
        try await first.save(.host(Host(vaultID: vault.id, address: "local.example.com")))
        let file = directory.appending(path: SyncCache.localFileName)
        try FileManager.default.copyItem(at: file, to: directory.appending(path: SyncCache.syncFileName))
        try Self.writeOldCache(in: directory) { _ in }
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: directory.appending(path: SyncCache.syncFileName), to: file)
        let reopened = try LocalVaultRepository(directory: directory, keyStore: keyStore)
        #expect(try await reopened.snapshot(of: vault.id).hosts.values.map(\.address) == ["local.example.com"])
    }
}
