#if DEBUG
import AppKit
import os
import SwiftUI
import TermioCore

/// DEBUG-only automation channel, so screens can be captured without synthetic input.
/// Post a distributed notification named `<bundle id>.debug` whose `object` is a command:
///
///     section hosts|keychain|knownHosts   group <name>   root   host <label>   groupDetails <name>
///     key <label>   newHost   newGroup   newKey   closePanel   sub keyPicker|themePicker|newKey
///     scroll top|bottom   search <text>   tag <name>|none   overlay vaultSwitcher|tagFilter|newHostMenu|none
///     confirm <label>   connect <label>   newtab   tab <n>   vault <name>   grid   list   empty   hittest <x> <y>
///
/// Results and errors go to the unified log (subsystem = bundle id, category `debug`).
struct DebugChannelView: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context _: Context) -> DebugChannelNSView {
        let view = DebugChannelNSView()
        view.model = model
        return view
    }

    func updateNSView(_: DebugChannelNSView, context _: Context) {}
}

final class DebugChannelNSView: NSView {
    weak var model: AppModel?
    private var token: (any NSObjectProtocol)?
    let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app", category: "debug")

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard token == nil, window != nil else { return }
        // `<bundle id>.debug`, or `<bundle id>.debug.<profile>` for a `-TermioDebugProfile` instance.
        let name = Notification.Name(AppProfile.current.debugNotificationName)
        token = DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
            let command = note.object as? String ?? ""
            MainActor.assumeIsolated { self?.run(command) }
        }
        log.notice("debug channel ready, window \(self.window?.windowNumber ?? 0, privacy: .public)")
    }

    // A flat command table reads best as one switch; it is DEBUG-only test plumbing.
    // swiftlint:disable:next cyclomatic_complexity
    private func run(_ line: String) {
        guard let model else { return }
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let verb = parts.first ?? ""
        let arg = parts.count > 1 ? parts[1] : ""
        log.notice("debug command: \(line, privacy: .public)")
        let snapshot = model.snapshot
        func host(_ label: String) -> Host? { snapshot.hosts.values.first { $0.displayName == label } }
        func group(_ name: String) -> HostGroup? { snapshot.groups.values.first { $0.name == name } }

        switch verb {
        case "section": if let section = VaultSection(rawValue: arg) { model.showSection(section) }
        case "group": if let group = group(arg) { model.tabs.selection = .vaults; model.navigate(to: group.id) }
        case "root": model.navigate(to: nil)
        case "host": if let host = host(arg) { model.tabs.selection = .vaults; model.openDetails(.host(host.id)) }
        case "groupDetails": if let group = group(arg) { model.openDetails(.group(group.id)) }
        case "key":
            if let key = snapshot.keys.values.first(where: { $0.label == arg }) {
                model.showSection(.keychain)
                model.openDetails(.key(key.id))
            }
        case "newHost": model.startNewHost()
        case "newGroup": model.startNewGroup()
        case "newKey": model.openNewKey()
        case "closePanel": model.closePanel()
        case "sub":
            let panels: [String: SubPanel] = ["keyPicker": .keyPicker, "themePicker": .themePicker, "newKey": .newKey]
            if let panel = panels[arg] { model.pushSubPanel(panel) }
        case "scroll": model.panelScrollRequest = arg
        case "search": model.tabs.selection = .vaults; model.search = arg
        case "tag": model.tagFilter = arg == "none" ? nil : arg
        case "overlay":
            let menus: [String: OverlayMenu] = [
                "vaultSwitcher": .vaultSwitcher, "tagFilter": .tagFilter, "newHostMenu": .newHostMenu, "newKeyMenu": .newKeyMenu,
            ]
            model.overlay = menus[arg]
        case "confirm": if let host = host(arg) { model.requestRemove(host.id) } else if let group = group(arg) { model.requestRemove(group.id) }
        case "cancel": model.confirm = nil
        case "connect": if let host = host(arg) { model.connect(host: host.id) }
        case "newtab": model.tabs.openNewTabPage()
        case "tab": if let number = Int(arg) { model.tabs.select(number: number) }
        case "vault":
            if let vault = model.store.vaults.first(where: { $0.name == arg }) { Task { await model.switchVault(to: vault.id) } }
        case "grid": model.gridMode = .grid
        case "list": model.gridMode = .list
        case "sort": if let sort = ItemSort(rawValue: arg) { model.sort = sort }
        case "empty": Task { await model.store.remove(Array(snapshot.hosts.keys) + Array(snapshot.groups.keys)) }
        case "hittest": hitTest(arg)
        default:
            // Feature commands live next to their feature (DebugChannel+<Feature>.swift).
            let handlers = [runSession, runLive, runAccount, runAccountFake, runVaultFake, runSFTPDrop, runKeychain, runSFTP, runShots]
            let handled = handlers.contains { $0(verb, arg, model) }
            if !handled { log.error("unknown debug command: \(line, privacy: .public)") }
        }
    }

    /// Logs which view would receive a click at window point (x, y) measured from the top-left.
    private func hitTest(_ arg: String) {
        let numbers = arg.split(separator: " ").compactMap { Double($0) }
        guard numbers.count == 2, let window, let frameView = window.contentView?.superview else { return }
        let point = NSPoint(x: numbers[0], y: window.frame.height - numbers[1])
        let hit = frameView.hitTest(point)
        let chain = sequence(first: hit, next: { $0?.superview }).prefix(4).map { $0.map { String(describing: type(of: $0)) } ?? "nil" }
        log.notice("hittest \(arg, privacy: .public) -> \(chain.joined(separator: " < "), privacy: .public)")
    }
}
#endif
