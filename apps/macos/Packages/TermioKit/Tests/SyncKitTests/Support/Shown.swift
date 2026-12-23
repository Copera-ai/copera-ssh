@testable import SyncKit
import TermioCore

extension SyncedVaultRepository {
    /// The changes the sheet of a vault shows now.
    func shownChanges(of vault: VaultID) -> Set<OrphanedChange.ID> {
        Set(orphanedChanges().first { $0.vault.id == vault }?.changes.map(\.id) ?? [])
    }
}
