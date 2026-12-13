import SwiftUI
import TermioCore

/// Entry point: one main window whose title-bar strip is the tab bar. The name shown by the
/// system comes from the bundle (brand/brand.json through the build settings).
@main
struct TermioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel.makeDefault()
    /// Sparkle (Termio/Updates): hourly checks, Settings › Updates, "Check for Updates…".
    @State private var updater = Updater()

    var body: some Scene {
        Window(AppBrand.displayName(), id: "main") {
            RootView()
                .environment(model)
                .task { await model.start() }
                .background(SettingsActionBridge(model: model))
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: Metrics.windowWidth, height: Metrics.windowHeight)
        .commands { AppCommands(model: model, updater: updater) }

        Settings {
            if let preferences = model.services?.preferences { SettingsView(preferences: preferences, account: model.account, updater: updater) }
        }
    }
}

extension AppModel {
    /// The vault store reads through a router: the "Local only" vaults on this Mac while signed
    /// out, the synced vaults once the account is ready (`AccountModel`). Live SSH/SFTP seams.
    /// DEBUG builds use invented demo data in memory unless launched with `-TermioDebugEmpty YES`
    /// or a `-TermioDebugProfile`, which open the real on-disk store (`DebugSeed.usesDemoData`).
    static func makeDefault() -> AppModel {
        #if DEBUG
        let localStore = DebugSeed.usesDemoData ? LocalStoreFactory.inMemory(seedsDemoData: true) : AppProfile.current.localStore
        #else
        let localStore = AppProfile.current.localStore
        #endif
        let account = AccountModel(localStore: localStore)
        let placeholder = Vault(id: .random(), name: "Personal", kind: .personal)
        let store = VaultStore(repository: account.router, placeholder: placeholder)
        account.store = store
        let services = AppServices(store: store)
        let sessions = SessionManager(services: services)
        let model = AppModel(
            store: store, seams: .live(services: services, sessions: sessions), services: services, account: account
        )
        sessions.model = model
        AppDelegate.services = services
        return model
    }
}

/// Menu commands and their shortcuts: ⌘T new tab, ⌘1…9 switch tabs, ⌘K search.
/// ⌘W is handled by `KeyShortcutMonitor` (it closes a session tab, or the window on a home tab).
struct AppCommands: Commands {
    let model: AppModel
    let updater: Updater

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { updater.checkForUpdates() }
                .disabled(!updater.isAvailable)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Tab") { model.tabs.openNewTabPage() }
                .keyboardShortcut("t", modifiers: .command)
            Button("New Host") { model.startNewHost() }
            Button("New Group") { model.startNewGroup() }
        }
        CommandGroup(after: .sidebar) {
            Button("Vaults") { model.tabs.selection = .vaults }
                .keyboardShortcut("1", modifiers: .command)
            Button("SFTP") { model.tabs.selection = .sftp }
                .keyboardShortcut("2", modifiers: .command)
            ForEach(3...9, id: \.self) { number in
                Button("Select Tab \(number)") { model.tabs.select(number: number) }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
            }
            Divider()
            Button("Search Hosts") { model.focusSearch() }
                .keyboardShortcut("k", modifiers: .command)
        }
    }
}

/// Hands SwiftUI's `openSettings` to the model (debug channel, in-app buttons).
private struct SettingsActionBridge: View {
    let model: AppModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Color.clear.onAppear { model.openSettings = { openSettings() } }
    }
}
