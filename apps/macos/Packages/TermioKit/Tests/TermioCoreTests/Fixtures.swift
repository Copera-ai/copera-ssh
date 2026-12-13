import Foundation
@testable import TermioCore

/// Foundation also exports `Host` (NSHost); the test module means the vault model.
typealias Host = TermioCore.Host

/// Builds a vault snapshot in memory. Fixture data only: invented labels, `*.example.com` hosts
/// and documentation addresses (`192.0.2.x`, `198.51.100.x`).
struct SnapshotBuilder {
    var snapshot: VaultSnapshot

    init(name: String = "Vault Alpha", kind: Vault.Kind = .personal) {
        snapshot = .empty(Vault(id: .random(), name: name, kind: kind))
    }

    var vaultID: VaultID { snapshot.vault.id }

    @discardableResult
    mutating func group(
        _ name: String, parent: ItemID? = nil, port: Int? = nil, username: String? = nil, password: String? = nil,
        keyID: ItemID? = nil, created: Date = Date()
    ) -> HostGroup {
        let group = HostGroup(
            vaultID: vaultID, name: name, parentID: parent, port: port, username: username, password: password,
            keyID: keyID, metadata: ItemMetadata(createdAt: created)
        )
        snapshot.groups[group.id] = group
        return group
    }

    @discardableResult
    mutating func host(
        _ label: String?, address: String = "app.example.com", parent: ItemID? = nil, port: Int? = nil,
        username: String? = nil, password: String? = nil, keyID: ItemID? = nil, tags: [String] = [],
        created: Date = Date()
    ) -> Host {
        let host = Host(
            vaultID: vaultID, address: address, label: label, port: port, username: username, password: password,
            keyID: keyID, parentID: parent, tags: tags, metadata: ItemMetadata(createdAt: created)
        )
        snapshot.hosts[host.id] = host
        return host
    }

    @discardableResult
    mutating func key(_ label: String, vault: VaultID? = nil) -> KeyItem {
        let key = KeyItem(vaultID: vault ?? vaultID, label: label, keyType: "ssh-ed25519", privateKey: "fixture-private", publicKey: "fixture-public")
        snapshot.keys[key.id] = key
        return key
    }
}

enum Fixture {
    static func vault(_ name: String = "Vault Alpha", kind: Vault.Kind = .personal) -> Vault {
        Vault(id: .random(), name: name, kind: kind)
    }

    static func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + seconds) }
}

/// Polls a main-actor condition until it holds or the timeout passes.
@MainActor
func eventually(timeout: Duration = .seconds(3), _ condition: @MainActor () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}
