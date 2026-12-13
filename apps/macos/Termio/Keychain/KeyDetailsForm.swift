import AppKit
import SwiftUI
import TermioCore
import UniformTypeIdentifiers

/// Key details (`.key(id)` panel): label (auto-saved), type, fingerprint, public key with Copy and
/// Export, passphrase management, Move / Copy / Remove in the header menu.
struct KeyDetailsForm: View {
    @Environment(AppModel.self) private var model
    let id: ItemID
    @State private var copied = false

    var body: some View {
        if let key = model.snapshot.keys[id] {
            PanelScaffold(title: "Key Details", itemID: id) {
                VaultSelectorCard(itemID: id)
                PanelCard(title: "General") {
                    HStack(spacing: 12) {
                        IconTile(symbol: "key.fill", fill: Palette.tileKey, size: 36)
                        InputField(placeholder: "Label", text: Binding(
                            get: { key.label },
                            set: { value in
                                guard var copy = model.snapshot.keys[id] else { return }
                                copy.label = value
                                model.store.update(.key(copy))
                            }
                        ))
                    }
                    KeyValueRow(label: "Type", value: key.typeDisplayName)
                    if let fingerprint = KeyImport.fingerprint(ofPublicKey: key.publicKey) {
                        VStack(alignment: .leading, spacing: 4) {
                            FieldCaption(text: "Fingerprint")
                            Text(fingerprint)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.white)
                                .textSelection(.enabled)
                                .lineLimit(2)
                        }
                    }
                }
                publicKeyCard(key)
                KeyPassphraseCard(key: key)
            } menu: {
                Button("Copy public key") { copy(key.publicKey) }.disabled(key.publicKey.isEmpty)
                Button("Export public key\u{2026}") { export(key) }.disabled(key.publicKey.isEmpty)
                Divider()
                TransferMenus(ids: [id])
                Divider()
                Button("Remove", role: .destructive) { model.requestRemove(id) }
            }
        }
    }

    private func publicKeyCard(_ key: KeyItem) -> some View {
        PanelCard(title: "Public key") {
            Text(key.publicKey.isEmpty ? "Not available" : key.publicKey)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Palette.textSecondary)
                .textSelection(.enabled)
                .lineLimit(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 10) {
                Button { copy(key.publicKey) } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight, fullWidth: true))
                Button { export(key) } label: {
                    Label("Export\u{2026}", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight, fullWidth: true))
            }
            .disabled(key.publicKey.isEmpty)
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    private func export(_ key: KeyItem) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = KeyImport.publicKeyFileName(label: key.label)
        panel.allowedContentTypes = [UTType(filenameExtension: "pub") ?? .plainText]
        panel.message = "Export the public key"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data((key.publicKey + "\n").utf8).write(to: url, options: .atomic)
        } catch {
            model.store.lastError = "The public key could not be written to \(url.lastPathComponent)."
        }
    }
}

/// `Type   ED25519` style row.
struct KeyValueRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label).font(Typo.body).foregroundStyle(Palette.textSecondary)
            Spacer()
            Text(value).font(Typo.body).foregroundStyle(.white)
        }
        .frame(height: 28)
    }
}
