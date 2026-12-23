import Foundation
import SyncKit
import TermioCore

// What only a person decides (docs/E2E-vaults.md §8.4, §9.3): changes that are not sent by
// themselves, and items that do not open. The screens ask first.
extension AccountModel {
    /// "Send to <vault>" and "Try again". `replace`: the changes that take the place of a newer version.
    func sendOrphanedChanges(of vault: VaultID, replacing replace: Set<OrphanedChange.ID>) async {
        await decide { try await $0.sendOrphanedChanges(of: vault, replacing: replace) }
    }

    /// `changes`: the ones that were on the screen.
    func copyOrphanedChanges(of vault: VaultID, to destination: VaultID, changes: Set<OrphanedChange.ID>) async {
        await decide { try await $0.copyOrphanedChanges(of: vault, to: destination, changes: changes) }
    }

    /// `changes`: the ones that were on the screen.
    func discardOrphanedChanges(of vault: VaultID, changes: Set<OrphanedChange.ID>) async {
        await decide { try await $0.discardOrphanedChanges(of: vault, changes: changes) }
    }

    func restoreUnreadableItem(_ item: ItemID, in vault: VaultID) async {
        await decide { try await $0.restoreUnreadableItems([item], in: vault) }
    }

    func deleteUnreadableItem(_ item: ItemID, in vault: VaultID) async {
        await decide { try await $0.deleteUnreadableItems([item], in: vault) }
    }

    private func decide(_ action: (SyncedVaultRepository) async throws -> Void) async {
        guard let repository else { return }
        await perform { try await action(repository) }
        statuses = await repository.statuses()
        await refreshHeld()
    }
}
