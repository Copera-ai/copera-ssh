import Foundation
import Observation
import SSHTransport
import SwiftUI
import TermioCore

/// A parsed known_hosts file waiting for the user's confirmation.
struct KnownHostsImportRequest: Identifiable {
    let id = UUID()
    var vault: VaultID
    var fileName: String
    var result: KnownHostsParseResult
    var new: [KnownHostEntry]
    /// Set when the file could not be read.
    var failure: String?
}

/// Hands a prepared import from the `KeyFormProviding` seam to the Known Hosts screen, which turns
/// it into the window's confirm modal. Nothing is saved before the user confirms.
@MainActor
@Observable
final class KnownHostsImportCenter {
    static let shared = KnownHostsImportCenter()

    var pending: KnownHostsImportRequest?

    /// Reads `~/.ssh/known_hosts` (or the DEBUG override). The only place the app reads `~/.ssh`.
    func prepare(vault: VaultID, store: VaultStore) {
        let url = KnownHostsFile.sourceURL()
        let display = url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        let existing = vault == store.currentVaultID ? Array(store.snapshot.knownHosts.values) : []
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let result = KnownHostsFile.parse(text)
            pending = KnownHostsImportRequest(
                vault: vault, fileName: display, result: result,
                new: KnownHostsFile.newEntries(result.entries, existing: existing)
            )
        } catch CocoaError.fileReadNoSuchFile {
            pending = KnownHostsImportRequest(vault: vault, fileName: display, result: .init(), new: [], failure: "There is no \(display) file on this Mac.")
        } catch {
            pending = KnownHostsImportRequest(vault: vault, fileName: display, result: .init(), new: [], failure: "\(display) could not be read.")
        }
    }
}

extension AppModel {
    /// Shows the confirm modal for a prepared import; saves the new entries only on confirm.
    func presentKnownHostsImport(_ request: KnownHostsImportRequest) {
        let store = store
        if let failure = request.failure {
            confirm = ConfirmRequest(title: "Import known hosts", message: failure, confirmTitle: "OK", confirmKind: .primary) {}
            return
        }
        let message = KnownHostsImportCopy.message(fileName: request.fileName, result: request.result, new: request.new)
        guard !request.new.isEmpty else {
            confirm = ConfirmRequest(title: "Import known hosts", message: message, confirmTitle: "OK", confirmKind: .primary) {}
            return
        }
        let title = request.new.count == 1 ? "Import 1 host" : "Import \(request.new.count) hosts"
        confirm = ConfirmRequest(title: "Import known hosts", message: message, confirmTitle: title, confirmKind: .primary) {
            for entry in request.new {
                await store.save(.knownHost(KnownHostsFile.item(entry, vault: request.vault)))
            }
        }
    }
}

/// Attach to a view that is on screen while Known Hosts is shown (its toolbar).
struct KnownHostsImportBridge: ViewModifier {
    @Environment(AppModel.self) private var model
    private let center = KnownHostsImportCenter.shared

    func body(content: Content) -> some View {
        content.onChange(of: center.pending?.id, initial: true) {
            guard let request = center.pending else { return }
            center.pending = nil
            model.presentKnownHostsImport(request)
        }
    }
}
