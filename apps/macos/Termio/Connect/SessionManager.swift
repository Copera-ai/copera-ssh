import Observation
import SwiftUI
import TermioCore

/// Owns one `SessionRuntime` per session tab: starts, restarts and ends connections, and draws
/// the tab (connecting screen, then the terminal).
@MainActor
final class SessionManager: SessionConnecting, SessionContentProviding {
    let services: AppServices
    weak var model: AppModel?
    private(set) var runtimes: [UUID: SessionRuntime] = [:]

    init(services: AppServices) {
        self.services = services
        observePreferences()
    }

    // MARK: SessionConnecting

    func connect(tab: UUID, target: SessionTarget, host: Host?, config _: EffectiveConfig?, tabs: SessionTabs) {
        if let existing = runtimes[tab], existing.target == target {
            existing.start()
            return
        }
        runtimes.removeValue(forKey: tab)?.close()
        let runtime = makeRuntime(tab: tab, target: target, host: host, tabs: tabs)
        runtimes[tab] = runtime
        runtime.start()
    }

    func disconnect(tab: UUID) {
        runtimes.removeValue(forKey: tab)?.close()
    }

    // MARK: SessionContentProviding

    func content(for context: SessionContext) -> AnyView {
        guard let runtime = runtimes[context.tab.id] else {
            return AnyView(ConnectingPlaceholder(context: context))
        }
        return AnyView(SessionScreen(runtime: runtime, context: context) { [weak self] in self?.editHostDetails(for: runtime) })
    }

    // MARK: Building runtimes

    func makeRuntime(tab: UUID, target: SessionTarget, host: Host?, tabs: SessionTabs) -> SessionRuntime {
        let themeID = host?.terminalTheme
        let runtime = SessionRuntime(
            tabID: tab, target: target, services: services, appearance: services.preferences.appearance(themeID: themeID)
        ) { [weak self] in self?.plan(for: target, fallback: host) }
        runtime.onStateChange = { [weak tabs] state in tabs?.setState(state, for: tab) }
        runtime.onCleanExit = { [weak self] in self?.model?.closeTab(tab) }
        if case let .host(_, hostID) = target {
            runtime.onSaveUsername = { [weak self] name in self?.editHost(hostID) { $0.username = name } }
            runtime.onSavePassword = { [weak self] password in self?.editHost(hostID) { $0.password = password } }
            runtime.onLegacyAlgorithmsEnabled = { [weak self] in self?.editHost(hostID) { $0.legacyAlgorithms = true } }
        }
        return runtime
    }

    private func plan(for target: SessionTarget, fallback: Host?) -> ConnectionPlan? {
        switch target {
        case .newTab:
            return nil
        case let .quickConnect(quick):
            return .forQuickConnect(quick)
        case let .host(_, hostID):
            let snapshot = services.store.snapshot
            guard let host = snapshot.hosts[hostID] ?? fallback else { return nil }
            if snapshot.hosts[hostID] != nil { refreshAppearance(hostID: hostID, themeID: host.terminalTheme) }
            return .forHost(host, in: snapshot)
        }
    }

    /// Saves a change to a host (Continue & Save, Save password, legacy toggle).
    private func editHost(_ id: ItemID, _ change: (inout Host) -> Void) {
        guard var host = services.store.snapshot.hosts[id] else { return }
        change(&host)
        Task { await services.store.save(.host(host)) }
    }

    /// Opens the host in the details panel (failure card › Edit host).
    func editHostDetails(for runtime: SessionRuntime) {
        guard let model, let id = runtime.plan?.hostID, model.snapshot.hosts[id] != nil else { return }
        model.tabs.selection = .vaults
        model.showSection(.hosts)
        model.openDetails(.host(id))
    }

    // MARK: Appearance

    private func refreshAppearance(hostID: ItemID, themeID: String?) {
        for runtime in runtimes.values where runtime.plan?.hostID == hostID {
            runtime.terminal.apply(services.preferences.appearance(themeID: themeID))
        }
    }

    /// Settings › Terminal changes re-apply to every open terminal.
    private func observePreferences() {
        let preferences = services.preferences
        withObservationTracking {
            _ = (preferences.fontName, preferences.fontSize, preferences.defaultThemeID, preferences.scrollbackLines)
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.applyPreferences()
                self?.observePreferences()
            }
        }
    }

    private func applyPreferences() {
        let snapshot = services.store.snapshot
        for runtime in runtimes.values {
            let theme = runtime.plan?.hostID.flatMap { snapshot.hosts[$0]?.terminalTheme }
            runtime.terminal.apply(services.preferences.appearance(themeID: theme))
        }
    }

    #if DEBUG
    func register(_ runtime: SessionRuntime) { runtimes[runtime.tabID] = runtime }
    #endif
}
