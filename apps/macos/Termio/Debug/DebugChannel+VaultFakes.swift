#if DEBUG
import APIKit
import Foundation
import SyncKit
import TermioCore

/// `vfake …` sharing states for screenshots. No network: they set `AccountModel` directly, mark the account ready and open the matching screen.
/// They act on the current vault, switching to the first shared vault when it is personal.
///
///     vfake members                      owner view: 4 members (all key states) + 1 pending invite
///     vfake ownerWaiting | ownerCode 123456
///     vfake inviteeInvited | inviteeCode 123456
///     vfake completed [invitee] | failed [invitee] | closed [invitee]
///     vfake rotation | waitingKey | readonly | orphaned | orphanedSheet | newVault | incoming
///     vfake status synced|syncing|offline|waitingKey|verification|rolledBack|rotating|error [pending]
///     vfake reset                        clears everything and restores the account state
///
/// Invented data only (`example.test`). Run `vfake reset` before quitting: marking the account
/// ready stores `account.mode`.
extension DebugChannelNSView {
    func runVaultFake(_ verb: String, _ arg: String, model: AppModel) -> Bool {
        guard verb == "vfake", let account = model.account else { return false }
        let words = arg.split(separator: " ").map(String.init)
        let command = words.first ?? ""
        let rest = Array(words.dropFirst())
        Task { @MainActor in
            if command == "reset" {
                Self.resetFakes(model, account)
                return
            }
            let vault = await Self.prepareFakes(model, account)
            Self.applyFake(command, rest, vault: vault, model: model, account: account)
        }
        return true
    }

    // MARK: Commands

    // A flat command table reads best as one switch; DEBUG-only plumbing.
    @MainActor
    // swiftlint:disable:next cyclomatic_complexity
    private static func applyFake(_ command: String, _ rest: [String], vault: Vault, model: AppModel, account: AccountModel) {
        let me = fakeMe
        let invitee = rest.first == "invitee"
        switch command {
        case "members":
            account.vaultInfo[vault.id] = fakeVault(vault, owner: me.id, role: .owner, members: 4)
            account.members[vault.id] = [
                VaultMemberInfo(userId: me.id, email: me.email, name: me.name, role: .owner, keyStatus: .me),
                VaultMemberInfo(userId: "u-sam", email: "sam.lee@example.test", name: "Sam Lee", role: .editor, keyStatus: .verified),
                VaultMemberInfo(userId: "u-jordan", email: "jordan@example.test", name: "Jordan Park", role: .viewer, keyStatus: .keyChanged),
                VaultMemberInfo(userId: "u-riley", email: "riley@example.test", name: "", role: .editor, keyStatus: .unverified),
            ]
            account.invites.outgoing = [fakeInvitation(vault, status: .pending)]
            model.sharing.open(.members(vault.id), account: account)
        case "ownerWaiting":
            account.ownerInvite = (fakeInvitation(vault, status: .pending), .waitingForInvitee)
        case "ownerCode":
            account.ownerInvite = (fakeInvitation(vault, status: .revealed), .showCode(rest.first ?? "482913"))
        case "inviteeInvited":
            account.inviteeInvite = (fakeIncoming(), .invited)
        case "inviteeCode":
            account.inviteeInvite = (fakeIncoming(status: .revealed), .showCode(rest.first ?? "482913"))
        case "completed":
            if invitee { account.inviteeInvite = (fakeIncoming(status: .completed), .completed) } else {
                account.ownerInvite = (fakeInvitation(vault, status: .completed), .completed)
            }
        case "failed":
            if invitee { account.inviteeInvite = (fakeIncoming(status: .revealed), .failed(.commitmentMismatch)) } else {
                account.ownerInvite = (fakeInvitation(vault, status: .revealed), .failed(.invitationRoundChanged))
            }
        case "closed":
            if invitee { account.inviteeInvite = (fakeIncoming(status: .cancelled), .closed(.cancelled)) } else {
                account.ownerInvite = (fakeInvitation(vault, status: .declined), .closed(.declined))
            }
        case "rotation":
            var info = fakeVault(vault, owner: me.id, role: .owner, members: 2)
            info.rotationPending = true
            account.vaultInfo[vault.id] = info
        case "waitingKey":
            account.statuses[vault.id] = VaultSyncStatus(phase: .waitingForKey, readOnly: true, showsStaleItems: true)
            model.store.lastError = AccountCopy.describe(SyncError.waitingForKey(vault.id))
        case "readonly":
            account.vaultInfo[vault.id] = fakeVault(vault, owner: "u-sam", role: .viewer, members: 3)
            account.statuses[vault.id] = VaultSyncStatus(phase: .synced, readOnly: true, lastSyncedAt: Date())
        case "orphaned", "orphanedSheet":
            let gone = Vault(id: VaultID("0000000000000000000000aa") ?? .random(), name: "Old Staging", kind: .shared)
            let items = model.snapshot.hosts.values.prefix(2).map(VaultItem.host) + model.snapshot.keys.values.prefix(1).map(VaultItem.key)
            account.orphaned = [OrphanedChanges(vault: gone, items: items, lostAccess: true)]
            if command == "orphanedSheet" { model.sharing.open(.orphaned(gone.id), account: account) }
        case "status":
            account.statuses[vault.id] = fakeStatus(rest)
        case "newVault":
            model.sharing.open(.newVault, account: account)
        case "incoming":
            account.invites.incoming = [fakeIncoming()]
            model.tabs.selection = .vaults
            model.overlay = .vaultSwitcher
        default:
            break
        }
    }

    // MARK: Setup and reset

    /// Marks the account ready (remembering the real state) and returns the shared vault to use.
    @MainActor
    private static func prepareFakes(_ model: AppModel, _ account: AccountModel) async -> Vault {
        if model.sharing.fakeRestore == nil {
            model.sharing.fakeRestore = (account.mode, account.state, account.user)
        }
        account.mode = .account
        account.state = .ready
        account.user = fakeMe
        model.tabs.selection = .vaults
        if let current = model.store.vaults.first(where: { $0.id == model.store.currentVaultID }), current.kind == .shared {
            return current
        }
        if let shared = model.store.vaults.first(where: { $0.kind == .shared }) {
            await model.switchVault(to: shared.id)
            return shared
        }
        let shared = Vault(id: .random(), name: "Team Servers", kind: .shared)
        try? await account.local.addVault(shared)
        await model.store.reload()
        await model.switchVault(to: shared.id)
        return shared
    }

    @MainActor
    private static func resetFakes(_ model: AppModel, _ account: AccountModel) {
        model.sharing.modal = nil
        model.overlay = nil
        model.store.lastError = nil
        account.ownerInvite = nil
        account.inviteeInvite = nil
        account.invites = APIInvites(incoming: [], outgoing: [])
        account.statuses = [:]
        account.vaultInfo = [:]
        account.members = [:]
        account.orphaned = []
        account.error = nil
        if let restore = model.sharing.fakeRestore {
            account.mode = restore.mode
            account.state = restore.state
            account.user = restore.user
            model.sharing.fakeRestore = nil
        }
    }

    // MARK: Invented values

    private static let date = "2026-12-01T10:00:00.000Z"

    private static var fakeMe: APIUser {
        APIUser(id: "u-alex", email: "alex@example.test", name: "Alex Rivera", hasKeys: true, createdAt: date)
    }

    private static func fakeVault(_ vault: Vault, owner: String, role: APIRole, members: Int) -> APIVault {
        let me = fakeMe
        return APIVault(
            id: vault.id.rawValue, name: vault.name, kind: .shared, ownerId: owner, keyVersion: 2, changeSeq: 40,
            rotationPending: false, memberCount: members, createdAt: date, updatedAt: date,
            me: APIMember(userId: me.id, email: me.email, name: me.name, role: role, joinedAt: date)
        )
    }

    private static func fakeInvitation(_ vault: Vault, status: APIInvitationStatus) -> APIInvitation {
        APIInvitation(
            id: "inv-out-1", vaultId: vault.id.rawValue, vaultName: vault.name, role: .editor, inviterId: fakeMe.id,
            inviterEmail: fakeMe.email, inviteeEmail: "casey@example.test", ownerPublicKey: "", status: status,
            createdAt: date, expiresAt: "2026-12-08T10:00:00.000Z"
        )
    }

    private static func fakeIncoming(status: APIInvitationStatus = .pending) -> APIInvitation {
        APIInvitation(
            id: "inv-in-1", vaultId: "0000000000000000000000bb", vaultName: "Platform Team", role: .viewer, inviterId: "u-morgan",
            inviterEmail: "morgan@example.test", inviteeEmail: fakeMe.email, ownerPublicKey: "", status: status,
            createdAt: date, expiresAt: "2026-12-08T10:00:00.000Z"
        )
    }

    private static func fakeStatus(_ words: [String]) -> VaultSyncStatus {
        let pending = words.count > 1 ? Int(words[1]) ?? 0 : 0
        let phases: [String: VaultSyncStatus.Phase] = [
            "synced": .synced, "syncing": .syncing, "offline": .offline, "waitingKey": .waitingForKey,
            "verification": .waitingForVerification, "rolledBack": .keyRolledBack, "rotating": .rotating,
            "error": .error("The server answered 503."),
        ]
        let phase = phases[words.first ?? ""] ?? .synced
        let readOnly = [.waitingForKey, .waitingForVerification, .keyRolledBack].contains(phase)
        return VaultSyncStatus(phase: phase, pendingChanges: pending, readOnly: readOnly, lastSyncedAt: Date())
    }
}
#endif
