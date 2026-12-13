import Foundation
import SSHTransport
import TermioCore

/// Known hosts backed by the vaults' `knownHost` items (the only trust store the app uses; ssh
/// never sees `~/.ssh/known_hosts`).
///
/// Lookups see every vault the user can read: a key trusted in any of them is trusted. New keys
/// are written to the vault of the connection that accepted them (`route(host:port:to:)`), else
/// to the fallback vault (the one on screen). Phase 7 swaps the repository, not this type.
actor VaultKnownHostsStore: KnownHostsStore {
    private let repository: any VaultRepository
    private let fallbackVault: @Sendable () async -> VaultID?
    private var destinations: [String: VaultID] = [:]

    init(repository: any VaultRepository, fallbackVault: @escaping @Sendable () async -> VaultID?) {
        self.repository = repository
        self.fallbackVault = fallbackVault
    }

    /// Keys accepted for `host:port` are saved into `vault` (call before connecting).
    func route(host: String, port: Int, to vault: VaultID) {
        destinations[Self.key(host, port)] = vault
    }

    func entries(host: String, port: Int) async -> [KnownHostEntry] {
        var seen = Set<KnownHostEntry>()
        var result: [KnownHostEntry] = []
        for item in await matching(host: host, port: port, keyType: nil) {
            let entry = KnownHostEntry(host: item.hostPattern, port: item.port, keyType: item.keyType, publicKey: item.publicKey)
            if seen.insert(entry).inserted { result.append(entry) }
        }
        return result
    }

    func save(_ entries: [KnownHostEntry]) async throws {
        for entry in entries {
            guard let vault = await destination(host: entry.host, port: entry.port) else { continue }
            let snapshot = try await repository.snapshot(of: vault)
            let exists = snapshot.knownHosts.values.contains {
                $0.hostPattern == entry.host && $0.port == entry.port && $0.keyType == entry.keyType && $0.publicKey == entry.publicKey
            }
            if exists { continue }
            let item = KnownHost(vaultID: vault, hostPattern: entry.host, port: entry.port, keyType: entry.keyType, publicKey: entry.publicKey)
            try await repository.save(.knownHost(item))
        }
    }

    func remove(host: String, port: Int, keyType: String?) async throws {
        let items = await matching(host: host, port: port, keyType: keyType)
        for (vault, group) in Dictionary(grouping: items, by: \.vaultID) {
            try await repository.remove(group.map(\.id), in: vault)
        }
    }

    // MARK: Private

    private func matching(host: String, port: Int, keyType: String?) async -> [KnownHost] {
        var result: [KnownHost] = []
        for vault in await repository.vaults() {
            guard let snapshot = try? await repository.snapshot(of: vault.id) else { continue }
            result += snapshot.knownHosts.values
                .filter { $0.hostPattern == host && $0.port == port && (keyType == nil || $0.keyType == keyType) }
                .sorted { $0.addedAt < $1.addedAt }
        }
        return result
    }

    private func destination(host: String, port: Int) async -> VaultID? {
        if let routed = destinations[Self.key(host, port)] { return routed }
        if let fallback = await fallbackVault() { return fallback }
        return await repository.vaults().first { $0.kind == .personal }?.id
    }

    private static func key(_ host: String, _ port: Int) -> String { "\(host.lowercased()):\(port)" }
}
