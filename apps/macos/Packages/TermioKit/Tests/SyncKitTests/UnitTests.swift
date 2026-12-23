import Foundation
import GRDB
@testable import SyncKit
import TermioCore
import Testing

@Suite struct ItemMergeTests {
    let base: ItemCodec.Document = ["kind": .string("host"), "address": .string("a.example.com"), "port": .number(22)]

    @Test func localWinsOnTheSameField() {
        var local = base
        local["port"] = .number(2222)
        var remote = base
        remote["port"] = .number(2200)
        #expect(ItemMerge.merge(base: base, local: local, remote: remote)["port"] == .number(2222))
    }

    @Test func remoteKeepsFieldsLocalDidNotTouch() {
        var local = base
        local["label"] = .string("Local label")
        var remote = base
        remote["username"] = .string("deploy")
        remote["address"] = .string("b.example.com")
        let merged = ItemMerge.merge(base: base, local: local, remote: remote)
        #expect(merged["label"] == .string("Local label"))
        #expect(merged["username"] == .string("deploy"))
        #expect(merged["address"] == .string("b.example.com"))
        #expect(merged["port"] == .number(22))
    }

    @Test func unknownFieldsArePreserved() {
        var local = base
        local["port"] = .number(2022)
        var remote = base
        remote["futureField"] = .object(["nested": .bool(true)])
        let merged = ItemMerge.merge(base: base, local: local, remote: remote)
        #expect(merged["futureField"] == .object(["nested": .bool(true)]))
        #expect(merged["port"] == .number(2022))
    }

    @Test func localRemovalWins() {
        var withLabel = base
        withLabel["label"] = .string("Old")
        var remote = withLabel
        remote["username"] = .string("ops")
        let local = base // label removed locally
        let merged = ItemMerge.merge(base: withLabel, local: local, remote: remote)
        #expect(merged["label"] == nil)
        #expect(merged["username"] == .string("ops"))
    }

    @Test func withoutBaseLocalFieldsWin() {
        var local = base
        local["port"] = .number(1)
        var remote = base
        remote["port"] = .number(2)
        remote["comment"] = .string("remote")
        let merged = ItemMerge.merge(base: nil, local: local, remote: remote)
        #expect(merged["port"] == .number(1))
        #expect(merged["comment"] == .string("remote"))
    }
}

@Suite struct SyncCacheTests {
    @Test func migratesInMemory() throws {
        let cache = try SyncCache()
        let tables = try cache.writer.read { try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type = 'table'") }
        for table in ["meta", "vaults", "keyVersions", "grants", "items", "outbox", "pins", "kept", "sent", "moves"] { #expect(tables.contains(table)) }
        #expect(cache.fileURL == nil)
        #expect(try cache.unsentCount() == 0)
    }

    @Test func onDiskPermissionsAndReopen() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "synckit-\(UUID().uuidString)/cache")
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        do {
            let cache = try SyncCache(directory: directory)
            try cache.enqueue(vaultId: "v", itemId: "i", baseRev: 0, keyVersion: 1, blob: Data([1, 2, 3]))
            try cache.restrictPermissions()
        }
        let dirMode = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int
        let fileMode = try FileManager.default.attributesOfItem(atPath: directory.appending(path: "sync.sqlite").path)[.posixPermissions] as? Int
        #expect(dirMode == 0o700)
        #expect(fileMode == 0o600)
        // Re-opening runs the (already applied) migrations again and keeps the data.
        let reopened = try SyncCache(directory: directory)
        #expect(try reopened.unsentCount() == 1)
        SyncCache.deleteFiles(in: directory)
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: "sync.sqlite").path))
    }

    @Test func outboxCoalescingKeepsPositionAndBaseRev() throws {
        let cache = try SyncCache()
        try cache.enqueue(vaultId: "v", itemId: "first", baseRev: 3, keyVersion: 1, blob: Data([1]))
        try cache.enqueue(vaultId: "v", itemId: "second", baseRev: 0, keyVersion: 1, blob: Data([2]))
        try cache.enqueue(vaultId: "v", itemId: "first", baseRev: 9, keyVersion: 2, blob: Data([3]))
        let entries = try cache.outbox()
        #expect(entries.map(\.itemId) == ["first", "second"])
        let first = try #require(entries.first)
        #expect(first.baseRev == 3)
        #expect(first.edits == 2)
        #expect(first.keyVersion == 2)
        #expect(first.blob == Data([3]))
        try cache.enqueue(vaultId: "v", itemId: "first", baseRev: 3, keyVersion: 2, blob: nil)
        let deleted = try #require(try cache.outboxEntry(vaultId: "v", itemId: "first"))
        #expect(deleted.deleted)
        #expect(deleted.edits == 3)
    }

    @Test func wipeEmptiesEveryTable() throws {
        let cache = try SyncCache()
        try cache.enqueue(vaultId: "v", itemId: "i", baseRev: 0, keyVersion: 1, blob: Data([1]))
        try cache.saveVault(VaultRecord(id: "v", info: Data("{}".utf8), cursor: 4, localMaxKeyVersion: 1, removed: false, position: 0))
        try cache.wipe()
        #expect(try cache.unsentCount() == 0)
        #expect(try cache.vaultRecords().isEmpty)
    }
}

/// A session with an on-disk cache: nothing the user typed reaches the database file.
@Suite struct OnDiskCacheTests {
    @Test func sealedRowsAndFileHoldNoPlaintext() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "synckit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var options = Harness.options
        options.cacheDirectory = directory
        let server = FakeServer()
        let (device, _) = try await Harness.account(server, email: "disk@example.com", options: options)
        let vault = try await device.vault()
        let marker = "PLAINTEXT-MARKER-DISK-7731"
        try await device.repo.save(.host(Host(vaultID: vault.id, address: "\(marker).example.com", password: marker)))
        device.api.setOffline(true) // keep one entry in the outbox as well
        try await device.repo.save(.host(Host(vaultID: vault.id, address: "queued.example.com", label: marker)))
        try await device.sync()

        let cache = try SyncCache(directory: directory)
        let rows = try cache.items(vaultId: vault.id.rawValue).compactMap(\.blob) + cache.outbox().compactMap(\.blob)
        #expect(rows.count >= 2)
        #expect(!Harness.contains(rows, marker: marker))
        let fileBytes = try Data(contentsOf: directory.appending(path: "sync.sqlite"))
        #expect(!Harness.contains([fileBytes], marker: marker))
        #expect(try await device.snapshot(vault.id).hosts.values.contains { $0.password == marker })
    }

    @Test func relaunchOfflineRestoresFromTheCache() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "synckit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var options = Harness.options
        options.cacheDirectory = directory
        let (device, _) = try await Harness.account(FakeServer(), email: "relaunch@example.com", options: options)
        let vault = try await device.vault()
        let host = Host(vaultID: vault.id, address: "cached.example.com", label: "From cache")
        try await device.repo.save(.host(host))
        try await device.sync()
        device.api.setOffline(true)
        let queued = Host(vaultID: vault.id, address: "queued.example.com")
        try await device.repo.save(.host(queued))
        try await device.repo.stop()

        let relaunched = AccountSession(api: device.api, keyStore: device.keyStore, options: options)
        try await relaunched.restore()
        #expect(await relaunched.state == .ready)
        #expect(await relaunched.user?.email == "relaunch@example.com")
        let repo = try #require(await relaunched.repository)
        let snapshot = try await repo.snapshot(of: vault.id)
        #expect(snapshot.hosts[host.id]?.label == "From cache")
        #expect(snapshot.hosts[queued.id] != nil)
        #expect(await repo.status(of: vault.id)?.pendingChanges == 1)
        device.api.setOffline(false)
        await repo.syncNow()
        #expect(await repo.status(of: vault.id)?.pendingChanges == 0)
    }
}
