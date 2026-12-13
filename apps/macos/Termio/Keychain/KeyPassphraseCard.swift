import SwiftUI
import TermioCore

/// Passphrase management of a stored key: add / change / remove (re-encrypts the OpenSSH text)
/// and whether the passphrase is saved in the vault.
struct KeyPassphraseCard: View {
    enum Editor: Equatable {
        case change
        case remove
        /// Turning "Save passphrase" on: the passphrase is checked against the key first.
        case save
    }

    @Environment(AppModel.self) private var model
    let key: KeyItem
    @State private var editor: Editor?
    @State private var current = ""
    @State private var new = ""
    @State private var repeated = ""
    @State private var saveNew = false
    @State private var error: String?
    @State private var working = false

    var body: some View {
        PanelCard(title: "Passphrase") {
            switch KeyImport.isEncrypted(key) {
            case nil:
                Text("The private key is not available on this device.")
                    .font(Typo.caption).foregroundStyle(Palette.textSecondary)
            case let encrypted?:
                Text(statusText(encrypted: encrypted))
                    .font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let editor {
                    editorView(editor, encrypted: encrypted)
                } else {
                    if encrypted {
                        SwitchRow(title: "Save passphrase", isOn: Binding(
                            get: { key.passphrase != nil },
                            set: { $0 ? open(.save) : forgetPassphrase() }
                        ))
                    }
                    HStack(spacing: 10) {
                        Button(encrypted ? "Change\u{2026}" : "Add passphrase\u{2026}") { open(.change) }
                            .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight, fullWidth: true))
                        if encrypted {
                            Button("Remove\u{2026}") { open(.remove) }
                                .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight, fullWidth: true))
                        }
                    }
                }
            }
        }
        .onChange(of: key.id) { editor = nil }
    }

    private func statusText(encrypted: Bool) -> String {
        guard encrypted else { return "This key has no passphrase." }
        return key.passphrase == nil
            ? "Protected by a passphrase. You will be asked for it when connecting."
            : "Protected by a passphrase, saved in this vault."
    }

    @ViewBuilder
    private func editorView(_ editor: Editor, encrypted: Bool) -> some View {
        let needsCurrent = encrypted && (key.passphrase == nil || editor == .save)
        if needsCurrent {
            InputField(icon: "lock.fill", placeholder: "Current passphrase", text: $current, isSecure: true, autoFocus: true)
                .onSubmit(apply)
        }
        if editor == .change {
            InputField(icon: "lock.rotation", placeholder: "New passphrase", text: $new, isSecure: true, autoFocus: !needsCurrent)
            InputField(icon: "lock.rotation", placeholder: "Repeat new passphrase", text: $repeated, isSecure: true)
                .onSubmit(apply)
            SwitchRow(title: "Save passphrase", isOn: $saveNew)
        }
        if let error { FormErrorLine(text: error) }
        HStack(spacing: 10) {
            Button("Cancel") { self.editor = nil }
                .buttonStyle(AppButtonStyle(kind: .ghost, height: Metrics.smallButtonHeight))
            Spacer()
            Button(action: apply) {
                HStack(spacing: 6) {
                    if working { ProgressView().controlSize(.small).tint(.white) }
                    Text(applyTitle(editor))
                }
            }
            .buttonStyle(AppButtonStyle(kind: editor == .remove ? .danger : .primary, height: Metrics.smallButtonHeight))
            .disabled(working || !canApply(editor, needsCurrent: needsCurrent))
        }
    }

    private func applyTitle(_ editor: Editor) -> String {
        switch editor {
        case .change: "Save"
        case .remove: "Remove passphrase"
        case .save: "Save passphrase"
        }
    }

    private func canApply(_ editor: Editor, needsCurrent: Bool) -> Bool {
        if needsCurrent, current.isEmpty { return false }
        if editor == .change { return !new.isEmpty && new == repeated }
        return true
    }

    private func open(_ editor: Editor) {
        current = ""
        new = ""
        repeated = ""
        saveNew = key.passphrase != nil
        error = nil
        self.editor = editor
    }

    private func forgetPassphrase() {
        var copy = key
        copy.passphrase = nil
        Task { await model.store.save(.key(copy)) }
    }

    private func apply() {
        guard let editor, !working else { return }
        let item = key
        let currentPass = current.isEmpty ? item.passphrase : current
        let newPass = new
        let save = saveNew
        working = true
        error = nil
        Task {
            let result = await KeyWork.run { () throws -> KeyItem in
                switch editor {
                case .save:
                    try KeyImport.verify(item, passphrase: currentPass)
                    var copy = item
                    copy.passphrase = currentPass
                    return copy
                case .remove:
                    return try KeyImport.changePassphrase(of: item, current: currentPass, new: nil, save: false)
                case .change:
                    return try KeyImport.changePassphrase(of: item, current: currentPass, new: newPass, save: save)
                }
            }
            working = false
            switch result {
            case let .success(updated):
                await model.store.save(.key(updated))
                self.editor = nil
            case let .failure(failure):
                error = KeyErrorText.message(for: failure)
            }
        }
    }
}
