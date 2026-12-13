import SSHTransport
import TermioCore
import Testing

private struct SilentResponder: PromptResponder {
    func respond(to _: AuthPrompt) async -> String? { nil }
    func confirmHostKey(_: UnknownHostKey) async -> HostKeyDecision { .reject }
}

@Suite struct ConnectionPlanTests {
    let vault = VaultID.random()

    private func snapshot(hosts: [Host], groups: [HostGroup] = [], keys: [KeyItem] = []) -> VaultSnapshot {
        var snapshot = VaultSnapshot.empty(Vault(id: vault, name: "Personal", kind: .personal))
        for host in hosts { snapshot.hosts[host.id] = host }
        for group in groups { snapshot.groups[group.id] = group }
        for key in keys { snapshot.keys[key.id] = key }
        return snapshot
    }

    @Test func inheritsFromGroups() throws {
        let outer = HostGroup(vaultID: vault, name: "Outer", username: "ops", password: "pw")
        let inner = HostGroup(vaultID: vault, name: "Inner", parentID: outer.id, port: 2222)
        let host = Host(vaultID: vault, address: " 192.0.2.5 ", startupCommand: "  ", parentID: inner.id)
        let plan = ConnectionPlan.forHost(host, in: snapshot(hosts: [host], groups: [outer, inner]))
        #expect(plan.address == "192.0.2.5")
        #expect(plan.port == 2222)
        #expect(plan.username == "ops")
        #expect(plan.password == "pw")
        #expect(plan.startupCommand == nil)
        #expect(plan.vaultID == vault)
        #expect(plan.hostID == host.id)
        let request = try plan.request(keepaliveInterval: 15, prompts: SilentResponder())
        #expect(request.username == "ops")
        #expect(request.keepalive.interval == 15)
        #expect(request.identity == nil)
        #expect(plan.endpoint == "SSH 192.0.2.5:2222")
    }

    @Test func quickConnectDefaults() {
        let plan = ConnectionPlan.forQuickConnect(QuickConnectTarget(username: "root", address: "192.0.2.9", port: nil))
        #expect(plan.port == 22)
        #expect(plan.username == "root")
        #expect(plan.hostID == nil)
        #expect(plan.vaultID == nil)
    }

    @Test func missingUsernameIsReported() {
        let plan = ConnectionPlan.forQuickConnect(QuickConnectTarget(address: "192.0.2.9"))
        #expect(throws: ConnectionPlan.Problem.missingUsername) {
            try plan.request(keepaliveInterval: 30, prompts: SilentResponder())
        }
    }

    @Test func plainKeyBecomesDecryptedIdentity() throws {
        let generated = try SSHPrivateKey.generate(.ed25519)
        let key = KeyItem(vaultID: vault, label: "k", keyType: "ssh-ed25519", privateKey: try generated.openSSHText())
        let host = Host(vaultID: vault, address: "192.0.2.1", username: "u", keyID: key.id)
        let plan = ConnectionPlan.forHost(host, in: snapshot(hosts: [host], keys: [key]))
        let request = try plan.request(keepaliveInterval: 30, prompts: SilentResponder())
        guard case .key = request.identity else { Issue.record("expected a decrypted key"); return }
    }

    @Test func encryptedKeyUnlocksWithSavedPassphrase() throws {
        let generated = try SSHPrivateKey.generate(.ed25519)
        let key = KeyItem(
            vaultID: vault, label: "k", keyType: "ssh-ed25519", privateKey: try generated.openSSHText(passphrase: "correct horse"),
            passphrase: "correct horse"
        )
        let host = Host(vaultID: vault, address: "192.0.2.1", username: "u", keyID: key.id)
        let plan = ConnectionPlan.forHost(host, in: snapshot(hosts: [host], keys: [key]))
        let request = try plan.request(keepaliveInterval: 30, prompts: SilentResponder())
        guard case let .encrypted(passphrase, unlock) = request.identity else { Issue.record("expected an encrypted identity"); return }
        #expect(passphrase == "correct horse")
        #expect(throws: (any Error).self) { try unlock("wrong") }
        #expect(try unlock("correct horse").publicKeyBlob == generated.publicKeyBlob)
    }

    @Test func garbageKeyIsAProblem() {
        let key = KeyItem(vaultID: vault, label: "broken", keyType: "ssh-ed25519", privateKey: "not a key")
        let host = Host(vaultID: vault, address: "192.0.2.1", username: "u", keyID: key.id)
        let plan = ConnectionPlan.forHost(host, in: snapshot(hosts: [host], keys: [key]))
        #expect(throws: ConnectionPlan.Problem.self) { try plan.request(keepaliveInterval: 30, prompts: SilentResponder()) }
    }

    @Test func legacyToggleLivesInExtras() throws {
        var host = Host(vaultID: vault, address: "192.0.2.1", username: "u")
        #expect(!host.legacyAlgorithms)
        host.legacyAlgorithms = true
        #expect(host.extras["legacyAlgorithms"] == .bool(true))
        let plan = ConnectionPlan.forHost(host, in: snapshot(hosts: [host]))
        #expect(try plan.request(keepaliveInterval: 30, prompts: SilentResponder()).legacyAlgorithms)
        host.legacyAlgorithms = false
        #expect(host.extras["legacyAlgorithms"] == nil)
    }
}
