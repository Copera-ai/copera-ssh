#if DEBUG
import Foundation
import TermioCore

/// Invented demo data for DEBUG builds, so every screen can be exercised without sync. Only
/// documentation addresses (RFC 5737) and `example.com` names; the keys are not real keys.
/// The demo data lives in memory. Launch with `-TermioDebugEmpty YES` (or any
/// `-TermioDebugProfile`) to use the real on-disk "Local only" store instead, without demo data.
@MainActor
enum DebugSeed {
    static var usesDemoData: Bool {
        !UserDefaults.standard.bool(forKey: "TermioDebugEmpty") && AppProfile.current.name == nil
    }

    static func populate(_ repository: any LocalVaults) async {
        let shared = Vault(id: .random(), name: "Shared Infra", kind: .shared)
        try? await repository.addVault(shared)
        guard let personal = await repository.vaults().first(where: { $0.kind == .personal }) else { return }
        try? await seedPersonal(personal.id, into: repository)
        try? await seedShared(shared.id, into: repository)
    }

    private static func date(_ minutesAgo: Double) -> ItemMetadata {
        ItemMetadata(createdAt: Date(timeIntervalSinceNow: -minutesAgo * 60))
    }

    private static func seedPersonal(_ vault: VaultID, into repository: any VaultRepository) async throws {
        let deploy = KeyItem(
            vaultID: vault, label: "deploy-ed25519", keyType: "ssh-ed25519",
            publicKey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDemoOnlyNotARealPublicKeyValue000000000 demo@example.com",
            metadata: date(900)
        )
        let legacy = KeyItem(
            vaultID: vault, label: "legacy-rsa", keyType: "ssh-rsa",
            publicKey: "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABDemoOnlyNotARealPublicKey demo@example.com", metadata: date(1_200)
        )
        let ecdsa = KeyItem(vaultID: vault, label: "ci-runner", keyType: "ecdsa-sha2-nistp256", metadata: date(300))
        for key in [deploy, legacy, ecdsa] { try await repository.save(.key(key)) }

        let production = HostGroup(vaultID: vault, name: "Production", username: "ops", keyID: deploy.id, metadata: date(800))
        let databases = HostGroup(vaultID: vault, name: "Databases", parentID: production.id, port: 2222, metadata: date(700))
        let web = HostGroup(vaultID: vault, name: "Web", parentID: production.id, metadata: date(650))
        let staging = HostGroup(vaultID: vault, name: "Staging", username: "deploy", metadata: date(600))
        let lab = HostGroup(vaultID: vault, name: "Home Lab", metadata: date(100))
        for group in [production, databases, web, staging, lab] { try await repository.save(.group(group)) }

        let hosts: [Host] = [
            Host(vaultID: vault, address: "192.0.2.21", label: "api-1", parentID: web.id, tags: ["prod"], metadata: date(500)),
            Host(vaultID: vault, address: "192.0.2.22", label: "api-2", parentID: web.id, tags: ["prod"], metadata: date(490)),
            Host(vaultID: vault, address: "db-primary.example.com", label: "db-primary", parentID: databases.id,
                 tags: ["prod", "postgres"], metadata: date(480)),
            Host(vaultID: vault, address: "db-replica.example.com", label: "db-replica", parentID: databases.id,
                 tags: ["postgres"], metadata: date(470)),
            Host(vaultID: vault, address: "198.51.100.14", label: "staging-app", parentID: staging.id, metadata: date(400)),
            Host(vaultID: vault, address: "198.51.100.15", parentID: staging.id, metadata: date(390)),
            Host(vaultID: vault, address: "nas.example.com", label: "nas", comment: "Storage box in the closet",
                 username: "admin", password: "demo-password", parentID: lab.id, tags: ["home"],
                 terminalTheme: "nord", metadata: date(90)),
            Host(vaultID: vault, address: "192.0.2.40", label: "pi-hole", username: "pi", parentID: lab.id,
                 tags: ["home"], metadata: date(80)),
            Host(vaultID: vault, address: "bastion.example.com", label: "bastion", username: "jump", keyID: legacy.id,
                 startupCommand: "tmux attach || tmux", metadata: date(60)),
            Host(vaultID: vault, address: "192.0.2.77", label: "build-box", keyID: ecdsa.id, metadata: date(30)),
        ]
        for host in hosts { try await repository.save(.host(host)) }
        try await repository.addTag("legacy", in: vault)

        let known: [KnownHost] = [
            KnownHost(vaultID: vault, hostPattern: "bastion.example.com", keyType: "ssh-ed25519",
                      publicKey: "AAAAC3NzaC1lZDI1NTE5AAAAIDemoFingerprintOnly0000000000000000000"),
            KnownHost(vaultID: vault, hostPattern: "198.51.100.14", port: 2222, keyType: "ecdsa-sha2-nistp256",
                      publicKey: "AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYDemoFingerprintOnly"),
            KnownHost(vaultID: vault, hostPattern: "192.0.2.21", keyType: "ssh-ed25519",
                      publicKey: "AAAAC3NzaC1lZDI1NTE5AAAAIDemoFingerprintTwo000000000000000000"),
        ]
        for entry in known { try await repository.save(.knownHost(entry)) }
    }

    private static func seedShared(_ vault: VaultID, into repository: any VaultRepository) async throws {
        let edge = HostGroup(vaultID: vault, name: "Edge", username: "edge")
        try await repository.save(.group(edge))
        for (index, label) in ["edge-a", "edge-b"].enumerated() {
            try await repository.save(.host(Host(vaultID: vault, address: "198.51.100.\(30 + index)", label: label, parentID: edge.id)))
        }
    }
}
#endif
