import SwiftUI
import TermioCore

/// Group Details: Vault, General (name, parent group), optional SSH defaults (port, username,
/// password, key) that every host and sub-group inside inherits, nearest group first.
struct GroupDetailsForm: View {
    @Environment(AppModel.self) private var model
    let id: ItemID
    let parent: ItemID?
    @State private var groupQuery = ""
    @State private var showsDefaults = false

    private var snapshot: VaultSnapshot { model.snapshot }
    private var stored: HostGroup? { snapshot.groups[id] }
    private var group: HostGroup { stored ?? HostGroup(id: id, vaultID: model.store.currentVaultID, name: "", parentID: parent) }
    private var isDraft: Bool { stored == nil }

    var body: some View {
        PanelScaffold(title: isDraft ? "New Group" : "Group Details", itemID: isDraft ? nil : id) {
            VaultSelectorCard(itemID: isDraft ? nil : id)
            PanelCard(title: "General") {
                HStack(spacing: 10) {
                    IconTile(symbol: "square.grid.2x2.fill", fill: Palette.tileGroup, size: 36)
                    InputField(placeholder: "Name", text: nameBinding, autoFocus: isDraft)
                }
                parentField.disabled(isDraft).opacity(isDraft ? 0.5 : 1)
            }
            if group.hasSSHDefaults || showsDefaults {
                defaultsCard
            } else {
                Button { showsDefaults = true } label: {
                    Label("Add SSH defaults", systemImage: "plus.circle")
                        .font(Typo.bodySemibold)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 56)
                        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.surface))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isDraft)
            }
        } menu: {
            Button("New Group Inside") { model.openDetails(.newGroup(.random(), parent: id)) }.disabled(isDraft)
            TransferMenus(ids: [id]).disabled(isDraft)
            Divider()
            Button("Remove", role: .destructive) { model.requestRemove(id) }.disabled(isDraft)
        }
    }

    @ViewBuilder private var parentField: some View {
        if let parentID = group.parentID, snapshot.groups[parentID] != nil, groupQuery.isEmpty {
            PickerRow(
                symbol: "square.grid.2x2.fill", placeholder: "Parent Group",
                value: snapshot.path(to: parentID).map(\.name).joined(separator: " \u{203A} "),
                onClear: { set { $0.parentID = nil } },
                action: {}
            )
        } else {
            TypeAheadField(
                icon: "square.grid.2x2.fill", placeholder: "Parent Group", options: parentOptions,
                createLabel: "Create Group", query: $groupQuery
            ) { option in
                guard let parentID = snapshot.groups.keys.first(where: { $0.string == option.id }) else { return }
                set { $0.parentID = parentID }
            } onCreate: { name in
                Task {
                    if let parentID = await model.createGroup(name: name, parent: nil, openDetails: false) {
                        set { $0.parentID = parentID }
                    }
                }
            }
        }
    }

    /// Every group except this one and its descendants (no cycles).
    private var parentOptions: [TypeAheadField.Option] {
        let excluded = snapshot.subtree(of: id)
        return snapshot.groups.values
            .filter { !excluded.contains($0.id) }
            .map { TypeAheadField.Option(id: $0.id.string, title: $0.name) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private var defaultsCard: some View {
        PanelCard {
            HStack(spacing: 8) {
                Text("SSH on").font(Typo.bodySemibold).foregroundStyle(.white)
                TextField("", text: portBinding, prompt: Text(inheritedPort).foregroundStyle(Palette.textPlaceholder))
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
            Text("Hosts and groups inside use these values unless they set their own.")
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(Palette.sectionDivider).frame(height: 1).padding(.vertical, 6)
            Text("Credentials").font(Typo.bodySemibold).foregroundStyle(.white).padding(.bottom, 2)
            InputField(icon: "person.fill", placeholder: "Username", text: optional(\.username))
            InputField(icon: "ellipsis.rectangle.fill", placeholder: "Password", text: optional(\.password), isSecure: true)
            PickerRow(
                symbol: "key.fill", placeholder: "Key", value: group.keyID.flatMap { snapshot.keys[$0] }?.label,
                onClear: { set { $0.keyID = nil } },
                action: { model.pushSubPanel(.keyPicker) }
            )
        }
    }

    private var inheritedPort: String {
        let ancestor = ConfigResolver.ancestors(of: group.parentID, vault: group.vaultID, groups: snapshot.groups)
            .first { $0.port != nil }?.port
        return "\(ancestor ?? EffectiveConfig.defaultPort)"
    }

    private func set(_ change: (inout HostGroup) -> Void) {
        var copy = group
        change(&copy)
        guard !isDraft || !copy.name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        model.store.update(.group(copy))
        if isDraft { model.details = .group(id) }
    }

    private var nameBinding: Binding<String> {
        Binding(get: { group.name }, set: { value in set { $0.name = value } })
    }

    private func optional(_ keyPath: WritableKeyPath<HostGroup, String?>) -> Binding<String> {
        Binding(
            get: { group[keyPath: keyPath] ?? "" },
            set: { value in set { $0[keyPath: keyPath] = value.isEmpty ? nil : value } }
        )
    }

    private var portBinding: Binding<String> {
        Binding(
            get: { group.port.map(String.init) ?? "" },
            set: { value in set { $0.port = Int(value.filter(\.isNumber)).flatMap { (1...65_535).contains($0) ? $0 : nil } } }
        )
    }
}
