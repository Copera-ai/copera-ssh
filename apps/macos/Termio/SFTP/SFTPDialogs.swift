import SFTPKit
import SwiftUI

/// The SFTP dialogs over the whole tab: conflict (highest priority), delete, permissions, new folder.
struct SFTPModalLayer: View {
    let workspace: SFTPWorkspace

    var body: some View {
        ZStack {
            if let conflict = workspace.transfers.conflict {
                SFTPConflictDialog(transfers: workspace.transfers, pending: conflict).id(conflict.id)
            } else if let modal = workspace.modal {
                switch modal {
                case let .delete(side, confirmation):
                    SFTPDeleteDialog(confirmation: confirmation) { workspace.modal = nil } onConfirm: {
                        workspace.confirmDelete(side, confirmation)
                    }
                case let .permissions(side, entry):
                    SFTPPermissionsDialog(entry: entry) { workspace.modal = nil } onApply: { mode in
                        workspace.applyPermissions(side, entry: entry, mode: mode)
                    }
                    .id(modal.id)
                case let .newFolder(side, suggested):
                    SFTPNewFolderDialog(name: suggested) { workspace.modal = nil } onCreate: { name in
                        workspace.createFolder(side, named: name)
                    }
                    .id(modal.id)
                }
            }
        }
        .animation(.fade, value: workspace.modal?.id)
        .animation(.fade, value: workspace.transfers.conflict?.id)
    }
}

/// ConfirmModal-style shell: dimmed backdrop, 75 pt header with title and X, body on `base`.
struct SFTPDialogShell<Content: View>: View {
    var title: String
    var width: CGFloat = 500
    var onCancel: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        ZStack {
            Palette.backdrop.contentShape(Rectangle()).onTapGesture(perform: onCancel)
            VStack(spacing: 0) {
                HStack {
                    Text(title).font(Typo.modalTitle).foregroundStyle(.white).lineLimit(1)
                    Spacer()
                    IconButton(symbol: "xmark", size: 28, symbolSize: 13, help: "Close", action: onCancel)
                }
                .padding(.leading, 28)
                .padding(.trailing, 20)
                .frame(height: 75)
                .background(Palette.surface)
                VStack(alignment: .leading, spacing: 16, content: content)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.base)
            }
            .frame(width: width)
            .clipShape(RoundedRectangle(cornerRadius: Radius.modal, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.modal, style: .continuous).strokeBorder(Palette.popoverBorder))
            .shadow(color: .black.opacity(0.5), radius: 30, y: 12)
        }
        .transition(.opacity)
        .onExitCommand(perform: onCancel)
    }
}

private struct SFTPDeleteDialog: View {
    let confirmation: DeleteConfirmation
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        SFTPDialogShell(title: confirmation.title, onCancel: onCancel) {
            Text(confirmation.message).font(Typo.body).foregroundStyle(Palette.textSecondary)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(confirmation.entries.prefix(5)) { entry in
                    HStack(spacing: 10) {
                        Image(systemName: SFTPFormat.symbol(entry))
                            .foregroundStyle(entry.isNavigable ? SFTPColors.folder : .white)
                            .frame(width: 20)
                        Text(entry.name).font(Typo.body).foregroundStyle(.white).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(SFTPFormat.size(entry)).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    }
                }
                if confirmation.entries.count > 5 {
                    Text("and \(confirmation.entries.count - 5) more").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.hover))
            HStack(spacing: 10) {
                Button("Cancel", action: onCancel).buttonStyle(AppButtonStyle(kind: .ghost)).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Delete", action: onConfirm).buttonStyle(AppButtonStyle(kind: .danger)).keyboardShortcut(.defaultAction)
            }
            .padding(.top, 8)
        }
    }
}

/// rwx grid for owner / group / others, the special bits, and the octal value kept in sync.
private struct SFTPPermissionsDialog: View {
    let entry: FileEntry
    let onCancel: () -> Void
    let onApply: (PermissionMode) -> Void
    @State private var mode: PermissionMode
    @State private var octal: String

    init(entry: FileEntry, onCancel: @escaping () -> Void, onApply: @escaping (PermissionMode) -> Void) {
        self.entry = entry
        self.onCancel = onCancel
        self.onApply = onApply
        let mode = PermissionMode(mode: entry.permissions)
        _mode = State(initialValue: mode)
        _octal = State(initialValue: mode.octal)
    }

    var body: some View {
        SFTPDialogShell(title: "Permissions of \u{201C}\(entry.name)\u{201D}", onCancel: onCancel) {
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 12) {
                GridRow {
                    Text("")
                    ForEach(PermissionMode.Bit.allCases, id: \.self) { bit in
                        Text(bit.rawValue.capitalized).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    }
                }
                ForEach(PermissionMode.Who.allCases, id: \.self) { who in
                    GridRow {
                        Text(who.rawValue.capitalized).font(Typo.bodyMedium).foregroundStyle(.white)
                        ForEach(PermissionMode.Bit.allCases, id: \.self) { bit in
                            Toggle("", isOn: binding(who, bit)).toggleStyle(.checkbox).labelsHidden()
                        }
                    }
                }
            }
            HStack(spacing: 18) {
                Toggle("Set user ID", isOn: special(\.setuid))
                Toggle("Set group ID", isOn: special(\.setgid))
                Toggle("Sticky", isOn: special(\.sticky))
            }
            .toggleStyle(.checkbox)
            .font(Typo.caption)
            .foregroundStyle(Palette.textSecondary)
            HStack(spacing: 12) {
                Text("Octal").font(Typo.body).foregroundStyle(Palette.textSecondary)
                TextField("", text: $octal)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundStyle(.white)
                    .frame(width: 70)
                    .modifier(FieldChrome(focused: false, hovering: false))
                    .onChange(of: octal) { _, text in
                        var next = mode
                        if next.setOctal(text) { mode = next }
                    }
                Text(mode.symbolic).font(.system(size: 13, design: .monospaced)).foregroundStyle(.white)
                Spacer()
            }
            HStack(spacing: 10) {
                Button("Cancel", action: onCancel).buttonStyle(AppButtonStyle(kind: .ghost)).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Apply") { onApply(mode) }
                    .buttonStyle(AppButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(mode.mode == entry.permissions)
            }
            .padding(.top, 8)
        }
    }

    private func binding(_ who: PermissionMode.Who, _ bit: PermissionMode.Bit) -> Binding<Bool> {
        Binding {
            mode[who, bit]
        } set: {
            mode[who, bit] = $0
            octal = mode.octal
        }
    }

    private func special(_ path: WritableKeyPath<PermissionMode, Bool>) -> Binding<Bool> {
        Binding {
            mode[keyPath: path]
        } set: {
            mode[keyPath: path] = $0
            octal = mode.octal
        }
    }
}

private struct SFTPNewFolderDialog: View {
    let onCancel: () -> Void
    let onCreate: (String) -> Void
    @State private var name: String

    init(name: String, onCancel: @escaping () -> Void, onCreate: @escaping (String) -> Void) {
        self.onCancel = onCancel
        self.onCreate = onCreate
        _name = State(initialValue: name)
    }

    var body: some View {
        SFTPDialogShell(title: "New folder", width: 440, onCancel: onCancel) {
            InputField(icon: "folder.fill", placeholder: "Folder name", text: $name, autoFocus: true)
                .onSubmit { onCreate(name) }
            HStack(spacing: 10) {
                Button("Cancel", action: onCancel).buttonStyle(AppButtonStyle(kind: .ghost)).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Create") { onCreate(name) }
                    .buttonStyle(AppButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.top, 8)
        }
    }
}

/// "Already exists": both sides' size and date, Overwrite / Skip / Keep both, "apply to all". A file
/// in the place of a folder is a question of its own: Skip is the default and it covers nothing else.
private struct SFTPConflictDialog: View {
    let transfers: SFTPTransferCenter
    let pending: SFTPTransferCenter.PendingConflict
    @State private var applyToAll = false

    var body: some View {
        let info = pending.info
        SFTPDialogShell(title: SFTPConflictCopy.title(info), onCancel: cancel) {
            Text(SFTPConflictCopy.message(info)).font(Typo.body).foregroundStyle(Palette.textSecondary)
            VStack(alignment: .leading, spacing: 8) {
                side(info.direction == .upload || info.direction == .localCopy ? "From this Mac" : "From the server", symbol: "arrow.right.circle.fill",
                     SFTPConflictCopy.detail(size: info.sourceSize, modified: info.sourceModified, isDirectory: info.sourceIsDirectory))
                side("Already there", symbol: "doc.on.doc.fill",
                     SFTPConflictCopy.detail(size: info.existingSize, modified: info.existingModified, isDirectory: info.existingIsDirectory))
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.hover))
            if !info.replacesOtherKind {
                Toggle("Do the same for every conflict in this session", isOn: $applyToAll)
                    .toggleStyle(.checkbox)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
            }
            HStack(spacing: 10) {
                Button("Stop") { answer(.cancel) }.buttonStyle(AppButtonStyle(kind: .ghost)).keyboardShortcut(.cancelAction)
                Spacer()
                if info.replacesOtherKind {
                    Button("Replace") { answer(.overwrite) }.buttonStyle(AppButtonStyle(kind: .danger))
                    Button("Keep both") { answer(.keepBoth) }.buttonStyle(AppButtonStyle(kind: .secondary))
                    Button("Skip") { answer(.skip) }.buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
                } else {
                    Button("Skip") { answer(.skip) }.buttonStyle(AppButtonStyle(kind: .secondary))
                    Button("Keep both") { answer(.keepBoth) }.buttonStyle(AppButtonStyle(kind: .secondary))
                    Button("Overwrite") { answer(.overwrite) }.buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
                }
            }
            .padding(.top, 8)
        }
    }

    private func side(_ label: String, symbol: String, _ detail: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Palette.textSecondary).frame(width: 20)
            Text(label).font(Typo.bodyMedium).foregroundStyle(.white)
            Spacer()
            Text(detail).font(Typo.caption).foregroundStyle(Palette.textSecondary)
        }
    }

    private func cancel() { answer(.cancel) }

    private func answer(_ resolution: ConflictResolution) {
        transfers.answer(resolution, applyToAll: applyToAll && resolution != .cancel)
    }
}
