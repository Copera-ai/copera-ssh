import Foundation

/// What signing in as someone else would delete (`docs/E2E.md` §5.5).
public struct AccountSwitch: Sendable, Equatable {
    /// Whose changes they are; nil when that is not known any more.
    public let email: String?
    /// Of their account: one person has another account in each workspace.
    public let workspaceName: String?
    /// Waiting, refused and kept ones.
    public let unsyncedChanges: Int

    public init(email: String?, workspaceName: String?, unsyncedChanges: Int) {
        self.email = email
        self.workspaceName = workspaceName
        self.unsyncedChanges = unsyncedChanges
    }

    public var message: String {
        let account = switch (email, workspaceName) {
        case let (email?, workspace?): "\(email) (\(workspace))"
        case let (email?, nil): email
        default: "another account"
        }
        return unsyncedChanges == 1
            ? "You have 1 unsynced change from \(account). It will be deleted if you continue."
            : "You have \(unsyncedChanges) unsynced changes from \(account). They will be deleted if you continue."
    }
}
