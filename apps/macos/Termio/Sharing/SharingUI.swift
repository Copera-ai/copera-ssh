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
        case orphaned(VaultID)
    }

    var modal: Modal?

    /// DEBUG fakes: the account state to restore on `vfake reset`.
    @ObservationIgnored var fakeRestore: (mode: AccountModel.Mode, state: AccountState?, user: APIUser?)?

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
        case .editor: "Editor"
        case .viewer: "Viewer"
        case .unknown: "Member"
        }
    }

    static func roleHint(_ role: APIRole) -> String {
        switch role {
        case .viewer: "Can open hosts and connect, cannot change anything"
        default: "Can add, edit and remove items"
        }
    }

    static func changes(_ count: Int) -> String { "\(count) change\(count == 1 ? "" : "s")" }

    static func compareHint(with name: String) -> String {
        "Compare this code with \(name) over a call or in person. Only continue if it matches exactly."
    }

    static let mismatchExplanation =
        "Different codes mean someone may be intercepting the invitation. A new round was started: compare the new code."

    static func closed(_ status: APIInvitationStatus) -> String {
        switch status {
        case .declined: "The invitation was declined."
        case .cancelled: "The invitation was cancelled."
        case .expired: "The invitation expired. Send a new one."
        case .completed: "The invitation was already completed."
        default: "The invitation is no longer open."
        }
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
