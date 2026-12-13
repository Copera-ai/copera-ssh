import Foundation
import SSHTransport
import TermioCore

/// What one connection needs, resolved from the vault (host → groups → defaults) or from quick
/// connect. Pure data: `request(...)` turns it into the transport's `ConnectionRequest`.
struct ConnectionPlan: Sendable, Equatable {
    var address: String
    var port: Int
    var username: String?
    var password: String?
    var key: KeyItem?
    var startupCommand: String?
    var legacyAlgorithms: Bool
    /// The host's vault (known hosts accepted for it are saved there); nil for quick connect.
    var vaultID: VaultID?
    var hostID: ItemID?

    enum Problem: Error, Equatable, Sendable {
        /// No username anywhere in the chain: ask for one (Continue & Save).
        case missingUsername
        /// The key could not be read (bad text, unsupported format).
        case unreadableKey(label: String, reason: String)
    }

    static func forHost(_ host: Host, in snapshot: VaultSnapshot) -> ConnectionPlan {
        let config = snapshot.effectiveConfig(for: host)
        return ConnectionPlan(
            address: host.address.trimmingCharacters(in: .whitespaces), port: config.port, username: config.username,
            password: config.password, key: config.keyID.flatMap { snapshot.keys[$0] },
            startupCommand: host.startupCommand.nonBlank, legacyAlgorithms: host.legacyAlgorithms,
            vaultID: host.vaultID, hostID: host.id
        )
    }

    static func forQuickConnect(_ target: QuickConnectTarget) -> ConnectionPlan {
        ConnectionPlan(
            address: target.address, port: target.port ?? EffectiveConfig.defaultPort, username: target.username.nonBlank,
            password: nil, key: nil, startupCommand: nil, legacyAlgorithms: false, vaultID: nil, hostID: nil
        )
    }

    /// `SSH host:port`, the connecting screen's subtitle.
    var endpoint: String { "SSH \(address):\(port)" }

    /// The transport request. Throws `Problem` when something must be fixed or asked first.
    func request(
        keepaliveInterval: Int, terminal: TerminalSettings = .init(), prompts: any PromptResponder
    ) throws(Problem) -> ConnectionRequest {
        guard let username = username.nonBlank else { throw .missingUsername }
        let identity = try identity()
        return ConnectionRequest(
            host: address, port: port, username: username, password: password.flatMap { $0.isEmpty ? nil : $0 },
            identity: identity, startupCommand: startupCommand, legacyAlgorithms: legacyAlgorithms,
            keepalive: Keepalive(interval: max(0, keepaliveInterval), countMax: 3), terminal: terminal, prompts: prompts
        )
    }

    private func identity() throws(Problem) -> SessionIdentity? {
        guard let key, !key.privateKey.isEmpty else { return nil }
        let parsed: ParsedPrivateKey
        do { parsed = try ParsedPrivateKey.parse(key.privateKey) } catch {
            throw .unreadableKey(label: key.label, reason: error.description)
        }
        if parsed.isEncrypted {
            return .encrypted(passphrase: key.passphrase.nonBlank) { passphrase in try parsed.decrypt(passphrase: passphrase) }
        }
        do { return .key(try parsed.decrypt(passphrase: nil)) } catch {
            throw .unreadableKey(label: key.label, reason: error.description)
        }
    }
}

extension Host {
    /// Per-host "legacy algorithms" toggle (item field `legacyAlgorithms`, kept in `extras`).
    var legacyAlgorithms: Bool {
        get { extras["legacyAlgorithms"]?.boolValue ?? false }
        set { extras["legacyAlgorithms"] = newValue ? .bool(true) : nil }
    }
}
