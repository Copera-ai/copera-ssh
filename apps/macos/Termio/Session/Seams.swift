import SwiftUI
import TermioCore

/// Everything a session tab needs to draw itself.
struct SessionContext {
    var tab: SessionTab
    /// The host of a `.host` target, nil for quick connect or when it was removed.
    var host: Host?
    var config: EffectiveConfig?
    /// Closes the tab (the connecting screen's Close button).
    var close: @MainActor () -> Void
}

/// Phase 5 replaces the placeholder with the connecting screen + SwiftTerm terminal.
@MainActor
protocol SessionContentProviding {
    func content(for context: SessionContext) -> AnyView
}

/// Phase 5: starts (or restarts) the connection behind a tab and reports state changes through
/// `SessionTabs.setState`. The placeholder leaves the tab in `connecting`.
@MainActor
protocol SessionConnecting {
    func connect(tab: UUID, target: SessionTarget, host: Host?, config: EffectiveConfig?, tabs: SessionTabs)
    func disconnect(tab: UUID)
}

/// Phase 8: the SFTP home tab content.
@MainActor
protocol SFTPContentProviding {
    func content(hosts: [Host]) -> AnyView
    /// Host menu › Connect › with SFTP: connect a pane of the SFTP tab to `host`.
    func open(host: Host)
}

/// Phase 6: key creation and known_hosts import.
@MainActor
protocol KeyFormProviding {
    /// The New key sub-panel. Call `onCreated` with the saved key id (the host picker selects it).
    func newKeyForm(vault: VaultID, store: VaultStore, onCreated: @escaping @MainActor (ItemID) -> Void) -> AnyView
    /// Known Hosts > Import. Must show what it will import and ask first.
    func importKnownHosts(vault: VaultID, store: VaultStore)
}

struct PlaceholderConnector: SessionConnecting {
    func connect(tab _: UUID, target _: SessionTarget, host _: Host?, config _: EffectiveConfig?, tabs _: SessionTabs) {}
    func disconnect(tab _: UUID) {}
}

struct PlaceholderSessionContent: SessionContentProviding {
    func content(for context: SessionContext) -> AnyView {
        AnyView(ConnectingPlaceholder(context: context))
    }
}

struct PlaceholderSFTPContent: SFTPContentProviding {
    func open(host _: Host) {}

    func content(hosts _: [Host]) -> AnyView {
        AnyView(
            EmptyStateView(
                symbol: "folder.fill",
                title: "File transfer",
                message: "Browse local and remote files side by side.\nThis view arrives in a later version."
            )
            .background(Palette.base)
        )
    }
}

struct PlaceholderKeyForms: KeyFormProviding {
    func newKeyForm(vault _: VaultID, store _: VaultStore, onCreated _: @escaping @MainActor (ItemID) -> Void) -> AnyView {
        AnyView(
            VStack(spacing: 12) {
                Image(systemName: "key.fill").font(.system(size: 22)).foregroundStyle(Palette.textSecondary)
                Text("Paste, import or generate a key.")
                    .font(Typo.body)
                    .foregroundStyle(Palette.textSecondary)
                Text("Key creation arrives in a later version.")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textPlaceholder)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        )
    }

    func importKnownHosts(vault _: VaultID, store _: VaultStore) {}
}
