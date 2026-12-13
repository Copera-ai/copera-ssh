#if DEBUG
import Foundation
import SSHTransport
import TermioCore

/// Keychain and Known Hosts debug commands:
///
///     keyform paste|import|generate        open Keychain > New key on that tab
///     keyform type ed25519|ecdsa|rsa       Generate: pick the key type
///     keyform sample plain|encrypted|public  Paste: fill with a key generated now (encrypted
///                                          uses a throwaway passphrase), or a public key line
///     keyform file <path>                  Import: load a key file (as if picked)
///     keyform passphrase <text>            fill the passphrase field (the channel logs every
///                                          command line: use throwaway values only)
///     keyform save                         press Save / Generate & save
///     keyform error <kind>                 show the inline error for a kind in
///                                          KeyErrorText.samples (wrong, public, ppk3, dsa, …)
///     keyDetail <label>                    open the key details panel
///     knownHostsImport                     Known Hosts > Import (preview modal; set the UserDefaults
///                                          key TermioDebugKnownHostsPath to read a temp file)
extension DebugChannelNSView {
    /// Keychain debug commands. Returns false when `verb` is not one of them.
    func runKeychain(_ verb: String, _ arg: String, model: AppModel) -> Bool {
        switch verb {
        case "keyform": keyForm(arg, model: model)
        case "keyDetail":
            guard let key = model.snapshot.keys.values.first(where: { $0.label == arg }) else {
                log.error("no key labelled \(arg, privacy: .public)")
                return true
            }
            model.showSection(.keychain)
            model.openDetails(.key(key.id))
        case "knownHostsImport":
            model.showSection(.knownHosts)
            model.seams.keyForms.importKnownHosts(vault: model.store.currentVaultID, store: model.store)
        default: return false
        }
        return true
    }

    private func keyForm(_ arg: String, model: AppModel) {
        let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
        let sub = parts.first ?? ""
        let value = parts.count > 1 ? parts[1] : ""
        if let mode = NewKeyFormState.Mode(rawValue: sub) {
            NewKeyFormState.debugInitialMode = mode
            model.openNewKey()
            NewKeyFormState.current?.mode = mode
            return
        }
        guard let form = NewKeyFormState.current else {
            log.error("keyform: no New key form on screen")
            return
        }
        switch sub {
        case "type": if let kind = KeyImport.GeneratedKind(rawValue: value) { form.kind = kind }
        case "sample": form.pastedKey = sampleKey(value)
        case "file": form.load(fileAt: URL(fileURLWithPath: (value as NSString).expandingTildeInPath))
        case "passphrase": form.passphrase = value
        case "save": form.save()
        case "error":
            if let error = KeyErrorText.samples[value] { form.error = KeyErrorText.message(for: error) } else {
                log.error("keyform error: unknown kind \(value, privacy: .public)")
            }
        default: log.error("keyform: unknown subcommand \(sub, privacy: .public)")
        }
    }

    /// Keys made on the spot, never real ones.
    private func sampleKey(_ kind: String) -> String {
        guard let key = try? SSHPrivateKey.generate(.ed25519, comment: "debug-sample") else { return "" }
        switch kind {
        case "encrypted": return (try? key.openSSHText(passphrase: "debug-sample")) ?? ""
        case "public": return key.authorizedKeysLine
        default: return (try? key.openSSHText()) ?? ""
        }
    }
}
#endif
