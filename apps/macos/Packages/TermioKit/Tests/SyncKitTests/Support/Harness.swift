import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing
import VaultCrypto

/// Foundation also exports `Host` (NSHost); the tests mean the vault model.
typealias Host = TermioCore.Host
typealias JSON = TermioCore.JSONValue

/// One app install: its API client, key store and account session.
struct TestDevice {
    let api: FakeAPI
    let keyStore: InMemoryKeyStore
    let session: AccountSession

    var repo: SyncedVaultRepository {
        get async throws {
            try #require(await session.repository)
        }
    }

    func sync() async throws { try await repo.syncNow() }

    /// The app is closed and opened again, with a cache on disk.
    func relaunched(_ options: AccountSession.Options) async throws -> TestDevice {
        await session.repository?.stop()
        let device = TestDevice(api: api, keyStore: keyStore, session: AccountSession(api: api, keyStore: keyStore, options: options))
        try await device.session.restore()
        return device
    }

    func edit(_ host: Host, _ change: (inout Host) -> Void) async throws {
        var edited = try #require(try await snapshot(host.vaultID).hosts[host.id])
        change(&edited)
        try await repo.save(.host(edited))
    }

    /// "Sign in with Copera" as the fake API's ``FakeAPI/ssoEmail`` (no browser is opened).
    func signIn() async throws { try await session.signIn(openURL: Harness.noBrowser) }

    /// The vault of the given kind (first match), or the named one.
    func vault(_ kind: Vault.Kind = .personal, named name: String? = nil) async throws -> Vault {
        let vaults = try await repo.vaults()
        let match = vaults.first { vault in
            if let name { return vault.name == name }
            return vault.kind == kind
        }
        return try #require(match)
    }

    func snapshot(_ vault: VaultID) async throws -> VaultSnapshot { try await repo.snapshot(of: vault) }
}

enum Harness {
    /// The fakes never open a URL; real code must not reach this either.
    static let noBrowser: @Sendable (URL) async -> Bool = { _ in false }

    static let options = AccountSession.Options(
        cacheDirectory: nil, deviceName: "Fixture Mac", preferSecureEnclave: false, pollInterval: .milliseconds(20)
    )

    /// A fresh install whose browser sign-in picks the Copera member `email`.
    static func device(_ server: FakeServer, email: String? = nil, options: AccountSession.Options = options) -> TestDevice {
        let api = FakeAPI(server: server, email: email)
        let keyStore = InMemoryKeyStore()
        return TestDevice(api: api, keyStore: keyStore, session: AccountSession(api: api, keyStore: keyStore, options: options))
    }

    /// The typed groups for a recovery key confirmation.
    static func groups(of confirmation: RecoveryKeyConfirmation) -> [Int: String] {
        let parts = confirmation.recoveryKey.split(separator: "-").map(String.init)
        return Dictionary(uniqueKeysWithValues: confirmation.groupsToConfirm.map { ($0, parts[$0]) })
    }

    /// First sign-in of a new member, key setup and the first sync. Returns the device and its
    /// recovery key.
    static func account(
        _ server: FakeServer, email: String, options: AccountSession.Options = options
    ) async throws -> (device: TestDevice, recoveryKey: String) {
        let device = device(server, email: email, options: options)
        try await device.signIn()
        let confirmation = try await device.session.beginAccountSetup()
        try await device.session.completeAccountSetup(confirmedGroups: groups(of: confirmation))
        try await device.sync()
        return (device, confirmation.recoveryKey)
    }

    /// Options of a device whose cache is a file in a new folder, which the test deletes.
    static func onDisk() -> (options: AccountSession.Options, directory: URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "synckit-\(UUID().uuidString)")
        var options = options
        options.cacheDirectory = directory
        return (options, directory)
    }

    /// Another device of an existing account, unlocked with the recovery key.
    static func secondDevice(_ server: FakeServer, email: String, recoveryKey: String) async throws -> TestDevice {
        let device = device(server, email: email)
        try await device.signIn()
        try await device.session.recover(recoveryKey: recoveryKey)
        try await device.sync()
        return device
    }

    /// Polls `condition` until it holds (SSE and flow tasks run concurrently).
    @MainActor
    static func waitUntil(
        _ what: String, timeout: Duration = .seconds(10), _ condition: @MainActor () async throws -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("timed out waiting for \(what)")
        throw CancellationError()
    }

    /// True when `marker` occurs in any of `blobs`.
    static func contains(_ blobs: [Data], marker: String) -> Bool {
        let needle = Data(marker.utf8)
        return blobs.contains { $0.range(of: needle) != nil }
    }
}
