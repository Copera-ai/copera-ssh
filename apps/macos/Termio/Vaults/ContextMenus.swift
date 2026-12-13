import SwiftUI
import TermioCore

/// Host card menu (v1 subset): Connect ▸, Edit Host Details, Move to ▸, Copy to ▸, Duplicate, Remove.
struct HostContextMenu: View {
    @Environment(AppModel.self) private var model
    let host: Host

    var body: some View {
        Menu {
            Button("with SSH") { model.connect(host: host.id) }
            Button("with SFTP") {
                model.tabs.selection = .sftp
                model.seams.sftpContent.open(host: host)
            }
        } label: {
            Label("Connect", systemImage: "bolt.horizontal.fill")
        }
        Button { model.openDetails(.host(host.id)) } label: {
            Label("Edit Host Details", systemImage: "pencil")
        }
        TransferMenus(ids: [host.id])
        Button { Task { await model.duplicate(host.id) } } label: {
            Label("Duplicate", systemImage: "plus.square.on.square")
        }
        Divider()
        Button(role: .destructive) { model.requestRemove(host.id) } label: {
            Label("Remove", systemImage: "trash")
        }
    }
}

/// Group card menu: the host menu without Duplicate; Connect is disabled for an empty group.
struct GroupContextMenu: View {
    @Environment(AppModel.self) private var model
    let group: HostGroup

    var body: some View {
        let hosts = model.snapshot.hosts.values.filter { $0.parentID.map(model.snapshot.subtree(of: group.id).contains) ?? false }
        Menu {
            Button("with SSH (\(hosts.count))") {
                for host in hosts.sorted(by: { $0.displayName < $1.displayName }) { model.connect(host: host.id) }
            }
        } label: {
            Label("Connect", systemImage: "bolt.horizontal.fill")
        }
        .disabled(hosts.isEmpty)
        Button { model.openDetails(.group(group.id)) } label: {
            Label("Edit Group Details", systemImage: "pencil")
        }
        TransferMenus(ids: [group.id])
        Divider()
        Button(role: .destructive) { model.requestRemove(group.id) } label: {
            Label("Remove", systemImage: "trash")
        }
    }
}

/// Key card menu: Edit, Move to ▸, Copy to ▸, Remove.
struct KeyContextMenu: View {
    @Environment(AppModel.self) private var model
    let key: KeyItem

    var body: some View {
        Button { model.openDetails(.key(key.id)) } label: { Label("Edit", systemImage: "pencil") }
        TransferMenus(ids: [key.id])
        Divider()
        Button(role: .destructive) { model.requestRemove(key.id) } label: { Label("Remove", systemImage: "trash") }
    }
}

/// Known host card menu: Move to ▸, Remove.
struct KnownHostContextMenu: View {
    @Environment(AppModel.self) private var model
    let knownHost: KnownHost

    var body: some View {
        Menu {
            vaultButtons { vault in model.requestTransfer([knownHost.id], to: vault, mode: .move) }
        } label: {
            Label("Move to", systemImage: "arrow.right.square")
        }
        .disabled(model.otherVaults.isEmpty)
        Divider()
        Button(role: .destructive) { model.requestRemove(knownHost.id) } label: { Label("Remove", systemImage: "trash") }
    }

    private func vaultButtons(_ action: @escaping (Vault) -> Void) -> some View {
        ForEach(model.otherVaults) { vault in Button(vault.name) { action(vault) } }
    }
}

/// `Move to ▸` and `Copy to ▸` with the other vaults (disabled when there is only one vault).
struct TransferMenus: View {
    @Environment(AppModel.self) private var model
    let ids: [ItemID]

    var body: some View {
        Menu {
            ForEach(model.otherVaults) { vault in
                Button(vault.name) { model.requestTransfer(ids, to: vault, mode: .move) }
            }
        } label: {
            Label("Move to", systemImage: "arrow.right.square")
        }
        .disabled(model.otherVaults.isEmpty)
        Menu {
            ForEach(model.otherVaults) { vault in
                Button(vault.name) { model.requestTransfer(ids, to: vault, mode: .copy) }
            }
        } label: {
            Label("Copy to", systemImage: "doc.on.doc")
        }
        .disabled(model.otherVaults.isEmpty)
    }
}
