import SwiftUI
import TermioCore

/// Phase 6: New key form (Paste | Import | Generate) and known_hosts import.
struct KeyForms: KeyFormProviding {
    let services: AppServices

    func newKeyForm(vault: VaultID, store: VaultStore, onCreated: @escaping @MainActor (ItemID) -> Void) -> AnyView {
        AnyView(NewKeyForm(vault: vault, store: store, onCreated: onCreated).id(vault))
    }

    /// Reads and parses the file now; the Known Hosts screen shows the preview and asks first.
    func importKnownHosts(vault: VaultID, store: VaultStore) {
        KnownHostsImportCenter.shared.prepare(vault: vault, store: store)
    }
}
