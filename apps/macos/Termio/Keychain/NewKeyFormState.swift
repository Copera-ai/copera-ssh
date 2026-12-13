import Foundation
import Observation
import SSHTransport
import TermioCore

/// State and actions of the New key form (Paste | Import | Generate).
@MainActor
@Observable
final class NewKeyFormState {
    enum Mode: String, CaseIterable {
        case paste
        case importFile = "import"
        case generate

        var title: String {
            switch self {
            case .paste: "Paste"
            case .importFile: "Import"
            case .generate: "Generate"
            }
        }
    }

    var mode: Mode = .paste { didSet { if mode != oldValue { resetInput() } } }
    var label = ""
    var pastedKey = "" { didSet { if pastedKey != oldValue { parsePasted() } } }
    var importedFileName: String?
    /// The parsed paste or file, before decryption.
    private(set) var parsed: ParsedPrivateKey?
    var passphrase = ""
    var savePassphrase = false
    var kind: KeyImport.GeneratedKind = .ed25519 { didSet { bits = KeyImport.sizes(for: kind).first ?? 0 } }
    var bits = 0
    var error: String?
    private(set) var working = false

    let vault: VaultID
    private let store: VaultStore
    private let onCreated: @MainActor (ItemID) -> Void

    init(vault: VaultID, store: VaultStore, onCreated: @escaping @MainActor (ItemID) -> Void) {
        self.vault = vault
        self.store = store
        self.onCreated = onCreated
        #if DEBUG
        if let mode = Self.debugInitialMode { self.mode = mode }
        #endif
    }

    #if DEBUG
    /// The form on screen (debug automation only).
    static weak var current: NewKeyFormState?
    /// Mode applied to the next form that opens (debug automation only).
    static var debugInitialMode: Mode?
    #endif

    /// The pasted or imported key needs its passphrase to be converted.
    var needsPassphrase: Bool { mode != .generate && parsed?.isEncrypted == true }

    var canSave: Bool {
        guard !working else { return false }
        switch mode {
        case .generate: return true
        case .paste, .importFile: return parsed != nil && (!needsPassphrase || !passphrase.isEmpty)
        }
    }

    var hint: String {
        switch kind {
        case .ed25519: "Recommended. Works with OpenSSH 6.5 and newer."
        case .ecdsa: "NIST curves. Works with OpenSSH 5.7 and newer."
        case .rsa: "For older servers and devices."
        }
    }

    // MARK: Input

    /// Reads a key file the user picked or dropped.
    func load(fileAt url: URL) {
        resetInput()
        mode = .importFile
        let name = url.lastPathComponent
        importedFileName = name
        if label.isEmpty { label = KeyImport.label(fromFileName: name) }
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            if let size = values.fileSize, size > KeyImport.maximumFileSize {
                throw SSHKeyError.invalidFormat("the file is too large to be a key")
            }
            parsed = try KeyImport.parse(data: Data(contentsOf: url))
            error = nil
        } catch {
            parsed = nil
            self.error = KeyErrorText.message(for: error)
        }
    }

    private func parsePasted() {
        guard mode == .paste else { return }
        let text = pastedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            parsed = nil
            error = nil
            return
        }
        do {
            let result = try KeyImport.parse(text: text)
            parsed = result
            error = nil
            if label.isEmpty, !result.comment.isEmpty { label = result.comment }
        } catch {
            parsed = nil
            self.error = KeyErrorText.message(for: error)
        }
    }

    private func resetInput() {
        parsed = nil
        importedFileName = nil
        error = nil
        passphrase = ""
        savePassphrase = false
        if mode != .paste { pastedKey = "" }
    }

    // MARK: Save

    func save() {
        guard canSave else { return }
        working = true
        error = nil
        let pass = passphrase.isEmpty ? nil : passphrase
        let label = label
        let work: @Sendable () throws -> KeyImport.Material
        switch mode {
        case .generate:
            let type = KeyImport.generationType(kind, bits: bits)
            work = { try KeyImport.generate(type, comment: label, passphrase: pass) }
        case .paste, .importFile:
            guard let parsed else { return }
            work = { try KeyImport.material(from: parsed, passphrase: pass) }
        }
        let keepPassphrase = savePassphrase && pass != nil
        Task {
            let result = await KeyWork.run(work)
            switch result {
            case let .success(material):
                let fallback = mode == .generate ? "\(KeyImport.generationType(kind, bits: bits).algorithm.displayName) key" : "Key"
                let item = KeyImport.item(
                    material, label: label.isEmpty ? fallback : label, vault: vault,
                    passphrase: pass, savePassphrase: keepPassphrase
                )
                await store.save(.key(item))
                working = false
                onCreated(item.id)
            case let .failure(failure):
                working = false
                error = KeyErrorText.message(for: failure)
            }
        }
    }
}

extension SSHKeyAlgorithm {
    /// `ED25519`, `ECDSA`, `RSA`.
    var displayName: String {
        switch self {
        case .ed25519: "ED25519"
        case .ecdsaP256, .ecdsaP384, .ecdsaP521: "ECDSA"
        case .rsa: "RSA"
        }
    }
}
