import APIKit
import Observation
import SwiftUI
import SyncKit
import TermioCore

/// UI-only state for sharing: which sharing modal is open. Sharing data itself lives in
/// `AccountModel`.
@MainActor
@Observable
final class SharingUI {
    enum Modal: Equatable {
        case newVault
        /// Signed out: a new vault on this Mac.
        case newLocalVault
        /// Signed out: rename a vault on this Mac.
        case renameLocalVault(VaultID)
        case members(VaultID)
        /// "Add people or teams…" over the workspace directory (back to Members when done).
        case addAccess(VaultID)
        case orphaned(VaultID)
        case unreadable(VaultID)
    }

    var modal: Modal?

    /// DEBUG fakes: the account state to restore on `vfake reset`.
    @ObservationIgnored var fakeRestore: (mode: AccountModel.Mode, state: AccountState?, user: APISession?)?

    func open(_ modal: Modal, account: AccountModel?) {
        account?.error = nil
        self.modal = modal
    }
}

extension VaultMemberInfo {
    var displayName: String { name.trimmingCharacters(in: .whitespaces).isEmpty ? email : name }
}

/// Our own wording for sharing screens.
enum SharingCopy {
    static func role(_ role: APIRole) -> String {
        switch role {
        case .owner: "Owner"
        case .manager: "Manager"
        case .editor: "Editor"
        case .viewer: "Viewer"
        case .unknown: "Member"
        }
    }

    static func roleHint(_ role: APIRole) -> String {
        switch role {
        case .manager: "Can also add and remove people and teams, and rotate the key"
        case .viewer: "Can open hosts and connect, cannot change anything"
        default: "Can add, edit and remove items"
        }
    }

    static func people(_ count: Int) -> String { "\(count) \(count == 1 ? "person" : "people")" }

    /// docs/E2E-vaults.md §7.4.
    static func compareHint(with name: String) -> String {
        "Compare this code with \(name) over a call or in person. Only continue if it matches exactly."
    }

    static let mismatchExplanation =
        "Different codes mean someone may be intercepting the verification. A new round was started: compare the new code."

    /// docs/E2E-vaults.md §9.4.
    static func removeAccess(_ name: String) -> String {
        "\(name) will lose access to new changes. They may have kept copies of passwords and keys they could already "
            + "see \u{2014} rotate those credentials on your servers."
    }

    /// docs/E2E-vaults.md §7.5.
    static func forgetKey(_ name: String) -> String {
        "\(name)'s security key is not the one you accepted before. This should not happen, even when someone is removed and "
            + "added again. Talk to \(name) before you continue."
    }

    static func ended(_ status: APIVerificationStatus) -> String {
        switch status {
        case .declined: "The verification was declined."
        case .cancelled: "The verification was cancelled."
        case .expired: "The verification expired. Start a new one from Members."
        case .completed: "The verification was already completed."
        default: "The verification is no longer open."
        }
    }

    /// Member state for the Members list: key problems first, then grant state.
    static func state(_ member: VaultMemberInfo) -> String {
        switch member.keyStatus {
        case .notSetUp: return "Not set up yet"
        case .keyChanged: return "Key changed"
        default: break
        }
        return member.state == .pending ? "Waiting for key" : "Active"
    }

    /// Title, symbol and tile colour for an item in a list.
    static func describe(_ item: VaultItem) -> (title: String, symbol: String, fill: Color) {
        switch item {
        case let .host(host): (host.displayName, "server.rack", Palette.tileHost)
        case let .group(group): (group.name, "square.grid.2x2.fill", Palette.tileGroup)
        case let .key(key): (key.label, "key.fill", Palette.tileKey)
        case let .knownHost(known): (known.displayName, "touchid", Palette.tileNeutral)
        case .unknown: ("Item from a newer version", "questionmark", Palette.tileNeutral)
        }
    }
}
