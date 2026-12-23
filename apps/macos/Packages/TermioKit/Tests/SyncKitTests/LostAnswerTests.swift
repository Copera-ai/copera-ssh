import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing
import VaultCrypto

/// A write whose answer was lost may be on the server (`docs/E2E-vaults.md` §8.5).
@Suite struct LostAnswerTests {
    /// Syncs once, loses the answer to the next item write, and goes offline.
    private func syncLosingTheAnswer(_ device: TestDevice, _ change: () async throws -> Void) async throws {
        device.api.setEventsMuted(true)
        device.api.setOffline(true)
        try await change()
        device.api.loseAnswer("putItem", thenOffline: true)
        device.api.setOffline(false)
        try await device.sync()
        #expect(device.api.isOffline)
    }

    private func reconnect(_ device: TestDevice) async throws {
        device.api.setOffline(false)
        try await device.sync()
    }

    @Test func syncingNowGoesOnWhenTheRunningRoundFails() async throws {
        let (device, _) = try await Harness.account(FakeServer(), email: "sync-now@example.com")
        let vault = try await device.vault()
        let repo = try await device.repo
        await repo.acquireNetwork()
        await repo.requestSync(refresh: true)
        let request = Task { await repo.syncNow() }
        try await Task.sleep(for: .milliseconds(50))
        device.api.dropNext("vaults")
        await repo.releaseNetwork()
        await request.value
        #expect(await repo.status(of: vault.id)?.phase == .synced)
    }

    @Test func anItemDeletedAfterItsCreationWasLostStaysDeleted() async throws {
        let setup = try await ConflictTests.setUp("lost-create@example.com")
        let (first, vault) = (setup.first, setup.vault.id)
        let host = Host(vaultID: vault, address: "lost-create.example.com")
        try await syncLosingTheAnswer(first) { try await first.repo.save(.host(host)) }
        try await first.repo.remove([host.id], in: vault)
        #expect(try await first.repo.status(of: vault)?.pendingChanges == 1) // A tombstone, not nothing.
        try await reconnect(first)
        try await setup.second.sync()
        #expect(try await first.snapshot(vault).hosts[host.id] == nil)
        #expect(try await setup.second.snapshot(vault).hosts[host.id] == nil)
        #expect(await setup.server.vaultState(vault.rawValue)?.items[host.id.string]?.deleted == true)
        #expect(try await first.repo.status(of: vault)?.isFullySynced == true)
    }

    @Test func aDeletedItemWhoseCreationNeverArrivedLeavesATombstone() async throws {
        let setup = try await ConflictTests.setUp("dropped-create@example.com")
        let (first, vault) = (setup.first, setup.vault.id)
        first.api.setEventsMuted(true)
        let host = Host(vaultID: vault, address: "dropped-create.example.com")
        first.api.setOffline(true)
        try await first.repo.save(.host(host))
        first.api.setOffline(false)
        first.api.dropNext("putItem")
        try await first.sync()
        first.api.setOffline(true)
        try await first.repo.remove([host.id], in: vault)
        try await reconnect(first)
        #expect(await setup.server.vaultState(vault.rawValue)?.items[host.id.string]?.deleted == true)
    }

    @Test func anItemThatNeverLeftThisMacIsJustForgotten() async throws {
        let (device, _) = try await Harness.account(FakeServer(), email: "never-sent@example.com")
        let vault = try await device.vault()
        device.api.setOffline(true)
        let host = Host(vaultID: vault.id, address: "never-sent.example.com")
        try await device.repo.save(.host(host))
        try await device.sync() // No connection was made, so the server cannot have it.
        try await device.repo.remove([host.id], in: vault.id)
        #expect(try await device.repo.status(of: vault.id)?.pendingChanges == 0)
    }

    @Test func anUndoAfterALostWriteIsKept() async throws {
        let tests = ConflictTests()
        let setup = try await ConflictTests.setUp("lost-undo@example.com")
        try await syncLosingTheAnswer(setup.first) { try await tests.edit(setup.first, setup) { $0.label = "Wrong" } }
        try await tests.edit(setup.first, setup) { $0.label = "Original" }
        try await reconnect(setup.first)
        try await setup.second.sync()
        for device in [setup.first, setup.second] {
            #expect(try await device.snapshot(setup.vault.id).hosts[setup.host.id]?.label == "Original")
        }
    }

    @Test func aLostWriteCountsEvenAfterARotation() async throws {
        let tests = ConflictTests()
        let setup = try await ConflictTests.setUp("lost-rotated@example.com")
        try await syncLosingTheAnswer(setup.first) { try await tests.edit(setup.first, setup) { $0.label = "Wrong" } }
        try await setup.second.sync()
        try await setup.second.repo.rotateKeys(of: setup.vault.id)
        try await tests.edit(setup.first, setup) { $0.label = "Original" }
        try await reconnect(setup.first)
        #expect(try await setup.first.snapshot(setup.vault.id).hosts[setup.host.id]?.label == "Original")
    }

    @Test func whatWasSentIsCachedAndNotTheEcho() async throws {
        let (device, _) = try await Harness.account(FakeServer(), email: "echo@example.com")
        let vault = try await device.vault()
        await device.api.server.setEchoesJunk(true)
        let host = Host(vaultID: vault.id, address: "echo.example.com")
        try await device.repo.save(.host(host))
        try await device.sync()
        let cached = try #require(try await device.repo.cache.item(vaultId: vault.id.rawValue, itemId: host.id.string))
        let runtime = try #require(await device.repo.runtimes[vault.id])
        #expect(ItemCodec.open(cached.readable, itemId: host.id, vaultId: vault.id, keys: runtime.keys) != nil)
    }
}
