import SwiftUI
import TermioCore

// MARK: Navigation and selection

extension AppModel {
    func showSection(_ newSection: VaultSection) {
        tabs.selection = .vaults
        guard section != newSection else { return }
        section = newSection
        closePanel()
        selection = nil
        overlay = nil
    }

    func navigate(to group: ItemID?) {
        location = group
        search = ""
        if let group {
            selection = group
            if isPanelOpen { openDetails(.group(group)) }
        } else if case .group = details {
            closePanel()
        }
    }

    /// Single click on a card: moves the selection only while the panel is open.
    func click(host id: ItemID) {
        guard isPanelOpen else { return }
        selection = id
        openDetails(.host(id))
    }

    func click(group id: ItemID) {
        navigate(to: id)
    }

    func openDetails(_ target: DetailsTarget) {
        subPanels = []
        details = target
        switch target {
        case let .host(id), let .group(id), let .key(id): selection = id
        case .newHost, .newGroup, .newKey: selection = nil
        }
    }

    func closePanel() {
        details = nil
        subPanels = []
        Task { await store.flushPendingSaves() }
    }

    func pushSubPanel(_ panel: SubPanel) { subPanels.append(panel) }

    func popSubPanel() { _ = subPanels.popLast() }

    func focusSearch() {
        tabs.selection = .vaults
        section = .hosts
        searchFocusRequest += 1
    }

    func switchVault(to vault: VaultID) async {
        overlay = nil
        guard vault != store.currentVaultID else { return }
        closePanel()
        location = nil
        selection = nil
        tagFilter = nil
        search = ""
        await store.switchVault(to: vault)
    }
}

// MARK: Sessions

extension AppModel {
    /// Double-click / Connect: opens a new session tab in the connecting state.
    func connect(host id: ItemID, in tab: UUID? = nil) {
        guard let host = snapshot.hosts[id] else { return }
        let target = SessionTarget.host(vault: host.vaultID, host: id)
        let tabID: UUID
        if let tab {
            tabs.replace(tab, with: target, title: host.displayName)
            tabID = tab
        } else {
            tabID = tabs.open(target, title: host.displayName)
        }
        seams.connector.connect(
            tab: tabID, target: target, host: host, config: snapshot.effectiveConfig(for: host), tabs: tabs
        )
    }

    /// Quick connect from the search field or the New-tab page (`ssh user@host -p 22`).
    @discardableResult
    func quickConnect(_ text: String, in tab: UUID? = nil) -> Bool {
        guard let target = QuickConnectTarget.parse(text) else { return false }
        let session = SessionTarget.quickConnect(target)
        let tabID: UUID
        if let tab {
            tabs.replace(tab, with: session, title: target.title)
            tabID = tab
        } else {
            tabID = tabs.open(session, title: target.title)
        }
        seams.connector.connect(tab: tabID, target: session, host: nil, config: nil, tabs: tabs)
        return true
    }

    func closeTab(_ id: UUID) {
        seams.connector.disconnect(tab: id)
        tabs.close(id)
    }

    func duplicateTab(_ id: UUID) {
        guard let source = tabs.tab(id), let newID = tabs.duplicate(id) else { return }
        var host: Host?
        if case let .host(_, hostID) = source.target { host = snapshot.hosts[hostID] }
        seams.connector.connect(
            tab: newID, target: source.target, host: host, config: host.map(snapshot.effectiveConfig(for:)), tabs: tabs
        )
    }

    func sessionContext(for tab: SessionTab) -> SessionContext {
        var host: Host?
        if case let .host(_, hostID) = tab.target { host = snapshot.hosts[hostID] }
        return SessionContext(
            tab: tab, host: host, config: host.map(snapshot.effectiveConfig(for:))
        ) { [weak self] in self?.closeTab(tab.id) }
    }
}

// MARK: Creating and editing

extension AppModel {
    func startNewHost() {
        overlay = nil
        tabs.selection = .vaults
        section = .hosts
        openDetails(.newHost(.random(), parent: location))
    }

    func startNewGroup() {
        overlay = nil
        tabs.selection = .vaults
        section = .hosts
        openDetails(.newGroup(.random(), parent: location))
    }

    /// Empty-state / draft flow: creates the host, then edits it in the panel.
    @discardableResult
    func createHost(address: String, parent: ItemID? = nil) async -> ItemID? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let host = Host(vaultID: store.currentVaultID, address: trimmed, parentID: parent)
        await store.save(.host(host))
        openDetails(.host(host.id))
        return host.id
    }

    @discardableResult
    func createGroup(name: String, parent: ItemID?, openDetails open: Bool = true) async -> ItemID? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let group = HostGroup(vaultID: store.currentVaultID, name: trimmed, parentID: parent)
        await store.save(.group(group))
        if open { openDetails(.group(group.id)) }
        return group.id
    }

    func openNewKey() {
        overlay = nil
        tabs.selection = .vaults
        section = .keychain
        openDetails(.newKey)
    }

    func duplicate(_ id: ItemID) async {
        guard let copy = await store.duplicate(id) else { return }
        if isPanelOpen, snapshot.hosts[copy] != nil { openDetails(.host(copy)) }
    }

    func requestRemove(_ id: ItemID) {
        overlay = nil
        if let host = snapshot.hosts[id] {
            confirm = ConfirmRequest(
                title: "Remove a host", message: "You are going to remove this host:",
                item: .init(symbol: "server.rack", fill: Palette.tileHost, title: host.displayName,
                            subtitle: HostQuery.subtitle(for: host, in: snapshot))
            ) { [weak self] in await self?.remove([id]) }
        } else if let group = snapshot.groups[id] {
            confirm = ConfirmRequest(
                title: "Remove a group",
                message: "You are going to remove this group and its sub-groups. Hosts inside move up one level.",
                item: .init(symbol: "square.grid.2x2.fill", fill: Palette.tileGroup, title: group.name,
                            subtitle: HostQuery.hostCountText(snapshot.hostCount(in: id)))
            ) { [weak self] in await self?.remove([id]) }
        } else if snapshot.keys[id] != nil {
            confirm = ConfirmRequest(title: "Remove key", message: "Are you sure you want to delete 1 key?") { [weak self] in
                await self?.remove([id])
            }
        } else if snapshot.knownHosts[id] != nil {
            confirm = ConfirmRequest(
                title: "Remove known host", message: "Are you sure you want to remove 1 known host?"
            ) { [weak self] in await self?.remove([id]) }
        }
    }

    func requestDeleteTag(_ tag: String) {
        overlay = nil
        let message = "Are you sure you want to delete tag \u{201C}\(tag)\u{201D}?"
        confirm = ConfirmRequest(title: "Remove tag", message: message) { [weak self] in
            guard let self else { return }
            if tagFilter == tag { tagFilter = nil }
            await store.deleteTag(tag)
        }
    }

    private func remove(_ ids: [ItemID]) async {
        if let id = details?.itemID, ids.contains(id) { closePanel() }
        if let location, ids.contains(where: { snapshot.subtree(of: $0).contains(location) }) {
            self.location = nil
        }
        if let selection, ids.contains(selection) { self.selection = nil }
        await store.remove(ids)
    }

    /// Move to / Copy to another vault. Asks whether referenced keys go along (`docs/E2E.md` §10).
    func requestTransfer(_ ids: [ItemID], to vault: Vault, mode: TransferMode) {
        let verb = mode == .move ? "Move" : "Copy"
        let run: @MainActor (KeyReferencePolicy) async -> Void = { [weak self] policy in
            guard let self else { return }
            if mode == .move { await remove(ids, transferTo: vault.id, policy: policy) } else {
                await store.transfer(ids, to: vault.id, mode: .copy, keys: policy)
            }
        }
        let sharedNote = vault.kind == .shared ? " Everyone in \(vault.name) will be able to see it." : ""
        if store.referencesKeys(ids) {
            confirm = ConfirmRequest(
                title: "\(verb) to \(vault.name)",
                message: "This uses a key from the keychain. Also copy the key to \(vault.name)?\(sharedNote)",
                confirmTitle: "Copy key too", confirmKind: .primary, secondaryTitle: "Without key",
                secondaryAction: { await run(.dropKeys) },
                action: { await run(.copyKeys) }
            )
        } else if !sharedNote.isEmpty {
            confirm = ConfirmRequest(
                title: "\(verb) to \(vault.name)", message: sharedNote.trimmingCharacters(in: .whitespaces),
                confirmTitle: verb, confirmKind: .primary
            ) { await run(.dropKeys) }
        } else {
            Task { await run(.dropKeys) }
        }
    }

    private func remove(_ ids: [ItemID], transferTo vault: VaultID, policy: KeyReferencePolicy) async {
        if let id = details?.itemID, ids.contains(id) { closePanel() }
        if let location, ids.contains(where: { snapshot.subtree(of: $0).contains(location) }) { self.location = nil }
        await store.transfer(ids, to: vault, mode: .move, keys: policy)
    }

    var otherVaults: [Vault] { store.vaults.filter { $0.id != store.currentVaultID } }
}
