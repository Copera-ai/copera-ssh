import SwiftUI
import TermioCore

/// Asks for a vault name: "New shared vault…" (signed in), "New vault…" on this Mac (signed
/// out), or "Rename…" of a vault on this Mac. A new vault becomes the current one.
struct VaultNameSheet: View {
    enum Purpose: Equatable {
        case newShared
        case newLocal
        case renameLocal(VaultID)
    }

    let account: AccountModel
    let purpose: Purpose
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @FocusState private var focused: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }

    private var copy: (title: String, text: String, action: String) {
        switch purpose {
        case .newShared:
            ("New shared vault",
             "Hosts, groups and keys in a shared vault are encrypted for each member you invite. You can invite people once it exists.",
             "Create vault")
        case .newLocal:
            ("New vault", "This vault stays on this Mac, encrypted. Sign in to sync it and share it with your team.", "Create vault")
        case .renameLocal:
            ("Rename vault", "The new name is used on this Mac.", "Rename")
        }
    }

    var body: some View {
        SharingModalCard(title: copy.title, onClose: close) {
            SharingText(copy.text)
            TextField("", text: $name, prompt: Text("Vault name").foregroundStyle(Palette.textPlaceholder))
                .sharingFieldStyle()
                .focused($focused)
                .onSubmit(submit)
            SharingErrorText(account: account)
        } footer: {
            Button("Cancel", action: close)
                .buttonStyle(AppButtonStyle(kind: .ghost))
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(action: submit) {
                HStack(spacing: 8) {
                    if account.busy { ProgressView().controlSize(.small) }
                    Text(copy.action)
                }
            }
            .buttonStyle(AppButtonStyle(kind: .primary))
            .keyboardShortcut(.defaultAction)
            .disabled(trimmed.isEmpty || account.busy)
        }
        .onAppear {
            if case let .renameLocal(vault) = purpose { name = model.store.vaults.first { $0.id == vault }?.name ?? "" }
            focused = true
        }
    }

    private func close() { model.sharing.modal = nil }

    private func submit() {
        guard !trimmed.isEmpty, !account.busy else { return }
        let name = trimmed
        Task {
            switch purpose {
            case .newShared:
                guard let vault = await account.createSharedVault(name: name) else { return }
                model.sharing.modal = nil
                await model.switchVault(to: vault.id)
            case .newLocal:
                guard let vault = await account.addLocalVault(name: name) else { return }
                model.sharing.modal = nil
                await model.switchVault(to: vault.id)
            case let .renameLocal(vault):
                await account.renameLocalVault(vault, to: name)
                if account.error == nil { model.sharing.modal = nil }
            }
        }
    }
}
