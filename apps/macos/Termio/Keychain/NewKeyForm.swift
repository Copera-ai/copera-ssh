import AppKit
import SSHTransport
import SwiftUI
import TermioCore
import UniformTypeIdentifiers

/// New key: `Paste | Import | Generate`. Used by Keychain > New key and by the host / group key
/// picker (`.newKey` sub-panel). Saves a `KeyItem` in OpenSSH form and reports its id.
struct NewKeyForm: View {
    @State private var state: NewKeyFormState

    init(vault: VaultID, store: VaultStore, onCreated: @escaping @MainActor (ItemID) -> Void) {
        _state = State(initialValue: NewKeyFormState(vault: vault, store: store, onCreated: onCreated))
    }

    var body: some View {
        @Bindable var state = state
        VStack(spacing: 16) {
            SegmentedBar(options: NewKeyFormState.Mode.allCases.map { ($0, $0.title) }, selection: $state.mode, height: 32)
            switch state.mode {
            case .paste: PasteSection(state: state)
            case .importFile: ImportSection(state: state)
            case .generate: GenerateSection(state: state)
            }
            if state.needsPassphrase || state.mode == .generate {
                PassphraseCard(state: state)
            }
            if let error = state.error { FormErrorLine(text: error) }
            Button(action: state.save) {
                HStack(spacing: 8) {
                    if state.working { ProgressView().controlSize(.small).tint(.white) }
                    Text(saveTitle)
                }
            }
            .buttonStyle(AppButtonStyle(kind: .primary, fullWidth: true))
            .disabled(!state.canSave)
        }
        .onAppear {
            #if DEBUG
            NewKeyFormState.current = state
            NewKeyFormState.debugInitialMode = nil
            #endif
        }
    }

    private var saveTitle: String {
        if state.working { return state.mode == .generate ? "Generating\u{2026}" : "Saving\u{2026}" }
        return state.mode == .generate ? "Generate & save" : "Save key"
    }
}

private struct LabelRow: View {
    @Bindable var state: NewKeyFormState

    var body: some View {
        HStack(spacing: 12) {
            IconTile(symbol: "key.fill", fill: Palette.tileKey, size: 36)
            InputField(placeholder: "Label", text: $state.label)
        }
    }
}

private struct PasteSection: View {
    @Bindable var state: NewKeyFormState

    var body: some View {
        PanelCard {
            LabelRow(state: state)
            FieldCaption(text: "Private key")
            TextEditor(text: $state.pastedKey)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.white)
                .scrollContentBackground(.hidden)
                .autocorrectionDisabled()
                .frame(height: 150)
                .padding(6)
                .overlay(alignment: .topLeading) {
                    if state.pastedKey.isEmpty {
                        Text("-----BEGIN OPENSSH PRIVATE KEY-----")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Palette.textPlaceholder)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .allowsHitTesting(false)
                    }
                }
                .modifier(FieldChrome(focused: false, hovering: false))
            if let parsed = state.parsed {
                ParsedSummary(parsed: parsed)
            }
        }
    }
}

private struct ImportSection: View {
    @Bindable var state: NewKeyFormState
    @State private var targeted = false

    var body: some View {
        PanelCard {
            LabelRow(state: state)
            VStack(spacing: 10) {
                Image(systemName: state.importedFileName == nil ? "tray.and.arrow.down" : "doc.text.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(Palette.textSecondary)
                Text(state.importedFileName ?? "Drop a private key file here")
                    .font(Typo.body)
                    .foregroundStyle(state.importedFileName == nil ? Palette.textSecondary : .white)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("OpenSSH, PEM (PKCS#1, SEC1, PKCS#8) or PuTTY .ppk")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textPlaceholder)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .strokeBorder(targeted ? Palette.accent : Palette.inputBorder, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            )
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first(where: \.isFileURL) else { return false }
                state.load(fileAt: url)
                return true
            } isTargeted: { targeted = $0 }
            Button("Choose key file\u{2026}", action: choose)
                .buttonStyle(AppButtonStyle(kind: .secondary, fullWidth: true))
            if let parsed = state.parsed {
                ParsedSummary(parsed: parsed)
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.message = "Choose a private key file"
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        state.load(fileAt: url)
    }
}

/// What was recognised before decryption: format, type, fingerprint when known.
private struct ParsedSummary: View {
    let parsed: ParsedPrivateKey

    private var title: String {
        let format = switch parsed.format {
        case .openSSH: "OpenSSH"
        case .pkcs1: "PEM (PKCS#1)"
        case .sec1: "PEM (SEC1)"
        case .pkcs8: "PKCS#8"
        case .ppk2: "PuTTY v2"
        case .ppk3: "PuTTY v3"
        }
        let type = parsed.algorithm.map { " \($0.displayName)" } ?? ""
        return "\(format)\(type) key" + (parsed.isEncrypted ? ", encrypted" : "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: "checkmark.circle.fill")
                .font(Typo.caption)
                .foregroundStyle(Palette.success)
            if let fingerprint = parsed.fingerprintSHA256 {
                Text(fingerprint)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Palette.textSecondary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}

private struct GenerateSection: View {
    @Bindable var state: NewKeyFormState

    var body: some View {
        PanelCard {
            LabelRow(state: state)
            FieldCaption(text: "Key type")
            SegmentedBar(
                options: [(.ed25519, "ED25519"), (.ecdsa, "ECDSA"), (.rsa, "RSA")],
                selection: $state.kind
            )
            .disabled(state.working)
            Text(state.hint).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            let sizes = KeyImport.sizes(for: state.kind)
            if !sizes.isEmpty {
                FieldCaption(text: state.kind == .rsa ? "Key size (bits)" : "Curve size (bits)").padding(.top, 6)
                SegmentedBar(options: sizes.map { ($0, String($0)) }, selection: $state.bits)
                    .disabled(state.working)
            }
        }
    }
}

private struct PassphraseCard: View {
    @Bindable var state: NewKeyFormState

    var body: some View {
        PanelCard {
            if state.needsPassphrase {
                Text("This key is encrypted. Enter its passphrase to import it.")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            InputField(
                icon: "lock.fill", placeholder: state.mode == .generate ? "Passphrase (optional)" : "Passphrase",
                text: $state.passphrase, isSecure: true
            )
            .onSubmit(state.save)
            SwitchRow(title: "Save passphrase", isOn: $state.savePassphrase, isDisabled: state.passphrase.isEmpty)
        }
    }
}
