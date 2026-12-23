import APIKit
import Foundation
import SyncKit
import TermioCore

/// User-facing text for account and sharing errors (never keys or tokens). SyncKit and APIKit
/// errors carry their own wording (`LocalizedError`).
enum AccountCopy {
    static func describe(_ error: any Error) -> String {
        switch error {
        case let error as SyncError: error.localizedDescription
        case let error as APIError: error.localizedDescription
        case let error as APIClientError: error.localizedDescription
        case let error as LocalVaultError: error.localizedDescription
        case let error as VaultRepositoryError: describe(error)
        default: "Something went wrong. Try again."
        }
    }

    static func describe(_ error: VaultRepositoryError) -> String {
        switch error {
        case .readOnly: "You can only view this vault."
        default: "That change could not be saved."
        }
    }

    /// One line for a vault's sync state (sidebar footer, banners); nil when nothing to say.
    static func status(_ status: VaultSyncStatus) -> String? {
        switch status.phase {
        case .synced: waiting(status) ?? held(status)
        case .syncing: "Syncing\u{2026}"
        case .offline:
            if waitingCount(status) > 0 { "Offline \u{2014} \(HeldCopy.changes(waitingCount(status))) will sync later" } else {
                held(status).map { "Offline \u{2014} \($0)" } ?? "Offline"
            }
        case .waitingForKey: "Waiting for new key"
        case .waitingForAccess: "Waiting for access"
        case .granterKeyChanged: "Security key changed"
        case .keyRolledBack: "This vault's key was rolled back by the server"
        case .rotating: "Rotating keys\u{2026}"
        case let .error(message): "Sync error: \(message)"
        }
    }

    /// Changes that go out by themselves (the refused ones wait for a person).
    private static func waitingCount(_ status: VaultSyncStatus) -> Int { max(0, status.pendingChanges - status.refusedChanges) }

    private static func waiting(_ status: VaultSyncStatus) -> String? {
        let count = waitingCount(status)
        return count > 0 ? "\(HeldCopy.changes(count)) waiting to sync" : nil
    }

    private static func held(_ status: VaultSyncStatus) -> String? {
        if status.refusedChanges > 0 { return "\(HeldCopy.changes(status.refusedChanges)) not saved to this vault" }
        return status.unreadableItems > 0 ? "\(HeldCopy.items(status.unreadableItems)) can't be read" : nil
    }

    /// The recovery key split into its groups (`XXXX-XXXX-…` → ["XXXX", …]).
    static func groups(of recoveryKey: String) -> [String] {
        recoveryKey.split(separator: "-").map(String.init)
    }
}
