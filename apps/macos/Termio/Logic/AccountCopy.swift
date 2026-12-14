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
        case .synced: status.pendingChanges > 0 ? "\(status.pendingChanges) changes waiting to sync" : nil
        case .syncing: "Syncing\u{2026}"
        case .offline:
            status.pendingChanges > 0
                ? "Offline \u{2014} \(status.pendingChanges) change\(status.pendingChanges == 1 ? "" : "s") will sync later"
                : "Offline"
        case .waitingForKey: "Waiting for new key"
        case .waitingForAccess: "Waiting for access"
        case .granterKeyChanged: "Security key changed"
        case .keyRolledBack: "This vault's key was rolled back by the server"
        case .rotating: "Rotating keys\u{2026}"
        case let .error(message): "Sync error: \(message)"
        }
    }

    /// The recovery key split into its groups (`XXXX-XXXX-…` → ["XXXX", …]).
    static func groups(of recoveryKey: String) -> [String] {
        recoveryKey.split(separator: "-").map(String.init)
    }
}
