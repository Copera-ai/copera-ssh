import AppKit
import SSHTransport
import TermioCore

/// Long-lived services shared by every tab: one SSH transport (askpass listener + private agent),
/// the vault-backed known-hosts store and the terminal preferences.
@MainActor
final class AppServices {
    let store: VaultStore
    let preferences: TerminalPreferences
    let knownHosts: VaultKnownHostsStore
    let transport: OpenSSHTransport

    init(store: VaultStore, preferences: TerminalPreferences = TerminalPreferences()) {
        self.store = store
        self.preferences = preferences
        knownHosts = VaultKnownHostsStore(repository: store.repository) { [weak store] in
            await MainActor.run { store?.currentVaultID }
        }
        transport = OpenSSHTransport(helpers: .bundled(), knownHosts: knownHosts)
    }

    /// Ends every session, the agent and the askpass listener (app quit).
    func shutdown() async {
        await transport.shutdown()
    }
}

/// Quits only after the transport has ended its ssh processes and the agent.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var services: AppServices?

    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard let services = MainActor.assumeIsolated({ Self.services }) else { return .terminateNow }
        Task { @MainActor in
            await services.shutdown()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
