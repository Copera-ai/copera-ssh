import SwiftUI
import TermioCore

/// Host Details: Vault, Address, General (label, comment, parent group, tags), SSH (port,
/// credentials, key), startup command, terminal theme. Every edit auto-saves.
struct HostDetailsForm: View {
    @Environment(AppModel.self) private var model
    let id: ItemID
    let parent: ItemID?
    @State private var groupQuery = ""
    @State private var tagQuery = ""

    private var snapshot: VaultSnapshot { model.snapshot }
    private var stored: Host? { snapshot.hosts[id] }
    private var host: Host { stored ?? Host(id: id, vaultID: model.store.currentVaultID, address: "", parentID: parent) }
    private var isDraft: Bool { stored == nil }

    var body: some View {
        let config = snapshot.effectiveConfig(for: host)
        PanelScaffold(title: isDraft ? "New Host" : "Host Details", itemID: isDraft ? nil : id) {
            VaultSelectorCard(itemID: isDraft ? nil : id)
            addressCard
            generalCard
            sshCard(config)
            sessionCard
        } menu: {
            Button("Connect") { connect() }.disabled(isDraft)
            Button("Duplicate") { Task { await model.duplicate(id) } }.disabled(isDraft)
            TransferMenus(ids: [id]).disabled(isDraft)
            Divider()
            Button("Remove", role: .destructive) { model.requestRemove(id) }.disabled(isDraft)
        } footer: {
            Button("Connect") { connect() }
                .buttonStyle(AppButtonStyle(kind: .primary, fullWidth: true))
                .disabled(isDraft || model.store.saveStatus[id] == .saving)
        }
    }

    // MARK: Cards

    private var addressCard: some View {
        PanelCard(title: "Address") {
            HStack(spacing: 10) {
                IconTile(symbol: "server.rack", fill: Palette.tileHost, size: 36)
                InputField(placeholder: "IP or Hostname", text: binding(\.address), autoFocus: isDraft)
            }
        }
    }

    private var generalCard: some View {
        PanelCard(title: "General") {
            InputField(icon: "character.cursor.ibeam", placeholder: "Label", text: optional(\.label))
            InputField(icon: "text.bubble", placeholder: "Comment", text: optional(\.comment), multiline: true)
            parentGroupField
            tagsField
        }
        .disabled(isDraft)
        .opacity(isDraft ? 0.5 : 1)
    }

    @ViewBuilder private var parentGroupField: some View {
        if let parentID = host.parentID, snapshot.groups[parentID] != nil, groupQuery.isEmpty {
            PickerRow(
                symbol: "square.grid.2x2.fill", placeholder: "Parent Group",
                value: snapshot.path(to: parentID).map(\.name).joined(separator: " \u{203A} "),
                onClear: { set { $0.parentID = nil } },
                action: {}
            )
        } else {
            TypeAheadField(
                icon: "square.grid.2x2.fill", placeholder: "Parent Group", options: groupOptions,
                createLabel: "Create Group", query: $groupQuery
            ) { option in
                guard let groupID = snapshot.groups.keys.first(where: { $0.string == option.id }) else { return }
                set { $0.parentID = groupID }
            } onCreate: { name in
                Task {
                    if let groupID = await model.createGroup(name: name, parent: nil, openDetails: false) {
                        set { $0.parentID = groupID }
                    }
                }
            }
        }
    }

    private var groupOptions: [TypeAheadField.Option] {
        snapshot.groups.values
            .map { group in
                let path = snapshot.path(to: group.parentID).map(\.name)
                return TypeAheadField.Option(
                    id: group.id.string, title: group.name, detail: path.isEmpty ? nil : path.joined(separator: " \u{203A} ")
                )
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private var tagsField: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !host.tags.isEmpty {
                FlowLayout {
                    ForEach(host.tags, id: \.self) { tag in
                        TagChip(tag: tag) { set { $0.tags.removeAll { $0 == tag } } }
                    }
                }
            }
            TypeAheadField(
                icon: "tag.fill", placeholder: "Tags",
                options: snapshot.tags.filter { !host.tags.contains($0) }.map { .init(id: $0, title: $0) },
                createLabel: "Create Tag", query: $tagQuery
            ) { option in
                set { $0.tags.append(option.title) }
            } onCreate: { name in
                set { $0.tags.append(name) }
            }
        }
    }

    private func sshCard(_ config: EffectiveConfig) -> some View {
        PanelCard {
            HStack(spacing: 8) {
                Text("SSH on").font(Typo.bodySemibold).foregroundStyle(.white)
                TextField("", text: portBinding, prompt: Text(verbatim: String(config.port)).foregroundStyle(Palette.textPlaceholder))
                    .textFieldStyle(.plain)
                    .font(Typo.body)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .frame(width: 58, height: 28)
                    .padding(.horizontal, 10)
                    .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.inputBorder))
                Text("port").font(Typo.bodySemibold).foregroundStyle(.white)
                Spacer()
            }
            Rectangle().fill(Palette.sectionDivider).frame(height: 1).padding(.vertical, 6)
            Text("Credentials").font(Typo.bodySemibold).foregroundStyle(.white).padding(.bottom, 2)
            InputField(
                icon: "person.fill", placeholder: inherited("Username", config.username, config.usernameSource),
                text: optional(\.username)
            )
            InputField(
                icon: "ellipsis.rectangle.fill",
                placeholder: inherited("Password", config.password.map { _ in "\u{2022}\u{2022}\u{2022}\u{2022}" }, config.passwordSource),
                text: optional(\.password), isSecure: true
            )
            keyRow(config)
        }
        .disabled(isDraft)
        .opacity(isDraft ? 0.5 : 1)
    }

    private func keyRow(_ config: EffectiveConfig) -> some View {
        let own = host.keyID.flatMap { snapshot.keys[$0] }
        let inheritedKey = config.keySource == .host ? nil : config.keyID.flatMap { snapshot.keys[$0] }
        return PickerRow(
            symbol: "key.fill", placeholder: inheritedKey.map { inherited("Key", $0.label, config.keySource) } ?? "Key",
            value: own?.label,
            onClear: { set { $0.keyID = nil } },
            action: { model.pushSubPanel(.keyPicker) }
        )
    }

    private var sessionCard: some View {
        PanelCard(title: "Session") {
            InputField(icon: "terminal.fill", placeholder: "Startup command", text: optional(\.startupCommand))
            let theme = TerminalTheme.named(host.terminalTheme)
            Button { model.pushSubPanel(.themePicker) } label: {
                HStack(spacing: 12) {
                    ThemeThumbnail(theme: theme)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Terminal theme").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                        Text(theme.name).font(Typo.body).foregroundStyle(.white)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.textSecondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .disabled(isDraft)
        .opacity(isDraft ? 0.5 : 1)
    }

    // MARK: Bindings

    private func set(_ change: (inout Host) -> Void) {
        var copy = host
        change(&copy)
        // A draft becomes a host with its first address character; an existing host may be
        // cleared while the user retypes it.
        guard !isDraft || !copy.address.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        model.store.update(.host(copy))
        if isDraft { model.details = .host(id) }
    }

    private func binding(_ keyPath: WritableKeyPath<Host, String>) -> Binding<String> {
        Binding(get: { host[keyPath: keyPath] }, set: { value in set { $0[keyPath: keyPath] = value } })
    }

    private func optional(_ keyPath: WritableKeyPath<Host, String?>) -> Binding<String> {
        Binding(
            get: { host[keyPath: keyPath] ?? "" },
            set: { value in set { $0[keyPath: keyPath] = value.isEmpty ? nil : value } }
        )
    }

    private var portBinding: Binding<String> {
        Binding(
            get: { host.port.map(String.init) ?? "" },
            set: { value in
                let digits = value.filter(\.isNumber)
                set { $0.port = Int(digits).flatMap { (1...65_535).contains($0) ? $0 : nil } }
            }
        )
    }

    private func inherited(_ label: String, _ value: String?, _ source: ConfigSource) -> String {
        guard let value, case let .group(groupID) = source, let group = snapshot.groups[groupID] else { return label }
        return "\(value) (from \(group.name))"
    }

    private func connect() {
        Task {
            await model.store.flushPendingSaves()
            model.connect(host: id)
        }
    }
}
