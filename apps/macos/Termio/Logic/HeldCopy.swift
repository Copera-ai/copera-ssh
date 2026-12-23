import Foundation
import SyncKit
import TermioCore

/// Our own wording for what waits for a person: kept and refused changes, items that do not open
/// and an unsettled recovery key.
enum HeldCopy {
    static func changes(_ count: Int) -> String { "\(count) change\(count == 1 ? "" : "s")" }

    static func items(_ count: Int) -> String { "\(count) item\(count == 1 ? "" : "s")" }

    // MARK: Kept and refused changes

    static func bannerTitle(_ orphan: OrphanedChanges) -> String {
        "\(changes(orphan.changes.count)) could not be saved to \(orphan.vault.name)"
    }

    static func bannerMessage(_ orphan: OrphanedChanges) -> String {
        if orphan.lostAccess { return "You no longer have access to that vault." }
        if isViewOnly(orphan) { return "You can only view that vault." }
        return "They are kept on this Mac until you choose what to do with them."
    }

    static func explanation(_ orphan: OrphanedChanges) -> String {
        let count = changes(orphan.changes.count)
        let name = orphan.vault.name
        if orphan.lostAccess { return "You no longer have access to \(name). \(count) made on this Mac never reached it." }
        if isViewOnly(orphan) {
            return "You can only view \(name), so \(count) made on this Mac \(orphan.changes.count == 1 ? "was" : "were") not saved there."
        }
        return "\(count) made on this Mac \(orphan.changes.count == 1 ? "is" : "are") not in \(name). Nothing is lost until you discard it."
    }

    private static func isViewOnly(_ orphan: OrphanedChanges) -> Bool {
        !orphan.canSend && orphan.changes.allSatisfy { $0.reason == .readOnly }
    }

    /// "Try again" for refused changes, "Send to <vault>" when some were kept from before.
    static func sendTitle(_ orphan: OrphanedChanges) -> String {
        orphan.changes.contains { $0.reason == .earlierAccess } ? "Send to \(orphan.vault.name)" : "Try again"
    }

    static let onePerItem = "One change of each item is sent at a time. The others stay in this list."

    static func hasSeveralPerItem(_ orphan: OrphanedChanges) -> Bool {
        let items = orphan.changes.compactMap { $0.item?.id }
        return orphan.canSend && Set(items).count < items.count
    }

    /// Second line of a change: what it does and why it waits.
    static func detail(_ change: OrphanedChange) -> String {
        let reason = switch change.reason {
        case .lostAccess: "Not sent before you lost access"
        case .earlierAccess: "Not sent yet"
        case .readOnly: "You can only view this vault"
        case .limitExceeded: "This vault is full"
        case .invalid: "The server did not accept it"
        case .tooLarge: "Too large to save"
        case .unreadable: "The current version can't be read"
        }
        return change.isDelete ? "Deletes the item \u{00B7} \(reason)" : reason
    }

    /// A move that ended because the destination refused an item.
    static func moveStopped(from source: String, to destination: String) -> String {
        "Some items could not be moved to \(destination). They are still in \(source)."
    }

    // MARK: Moving what is on this Mac into the account

    static func moveTitle(_ problem: MoveProblem) -> String {
        switch problem.question {
        case .ofAnotherAccount: return "Items on this Mac were moving into another account"
        case .ofUnknownAccount: return "Some vaults are still on this Mac"
        case .vaultChanged:
            let names = problem.names.joined(separator: ", ")
            return names + (problem.names.count > 1 ? " are shared or have a new owner" : " is shared or has a new owner")
        case nil: break
        }
        guard !problem.names.isEmpty else { return "The items on this Mac are not in your account yet" }
        return "\(items(problem.names.count)) on this Mac \(problem.names.count == 1 ? "is" : "are") not in your account yet"
    }

    static func moveButton(_ problem: MoveProblem) -> String {
        switch problem.question {
        case .ofAnotherAccount, .ofUnknownAccount: "Move them here"
        case .vaultChanged: "Use a new vault"
        case nil: "Try again"
        }
    }

    /// The other way to go on, when there is one.
    static func moveAlternative(_ problem: MoveProblem) -> String? { problem.question == .vaultChanged ? "Continue there" : nil }

    /// Which ones, why when it is known, and that they are safe.
    static func moveMessage(_ problem: MoveProblem) -> String {
        switch problem.question {
        case .ofAnotherAccount: return "They have not all arrived there. They are still on this Mac."
        case .ofUnknownAccount: return "Some of their items may not be in your account. Move them here to have everything on your other devices."
        case .vaultChanged: return "Items on this Mac were moving there. Nothing more goes there until you choose."
        case nil: break
        }
        let shown = problem.names.prefix(3)
        let more = problem.names.count - shown.count
        let names = shown.joined(separator: ", ") + (more > 0 ? " and \(more) more" : "")
        return [names.isEmpty ? nil : names + ".", problem.reason, "Nothing is deleted from this Mac until everything has arrived."]
            .compactMap(\.self).joined(separator: " ")
    }

    /// After "Sign in to sync"; nil when there was nothing to move.
    static func moved(items count: Int, vaults: Int, copies: Int) -> String? {
        guard count > 0 || vaults > 0 else { return nil }
        let what = "\(count) local item\(count == 1 ? "" : "s")"
        let moved = vaults > 0
            ? "\(what) and \(vaults) vault\(vaults == 1 ? "" : "s") moved into your account."
            : "\(what) moved into your personal vault."
        guard copies > 0 else { return moved }
        return moved + " \(copies) had another version there and \(copies == 1 ? "was" : "were") kept as \(copies == 1 ? "a copy" : "copies")."
    }

    // MARK: Items that do not open

    static func unreadableTitle(_ count: Int, in vault: String) -> String { "\(items(count)) in \(vault) can't be read" }

    static let unreadableExplanation =
        "Their current version does not open on this Mac. Nothing changes until you choose. If a newer version of "
            + "\(AppBrand.displayName()) is available, update first."

    // MARK: Recovery key

    static func recoveryTitle(_ notice: RecoveryKeyNotice) -> String {
        switch notice {
        case .unconfirmed: "Keep both recovery keys"
        case .newKeyWorks: "Your new recovery key works"
        case .previousKeyWorks: "Your recovery key was not changed"
        case .changedElsewhere: "Your recovery key was changed on another device"
        }
    }

    static func recoveryMessage(_ notice: RecoveryKeyNotice) -> String {
        switch notice {
        case .unconfirmed:
            "We could not confirm the change. Keep both your previous recovery key and the new one until this app "
                + "confirms which one works."
        case .newKeyWorks: "The previous one no longer does."
        case .previousKeyWorks: "Keep using the previous one."
        case .changedElsewhere: "Use that one, or create a new key in Settings."
        }
    }
}
