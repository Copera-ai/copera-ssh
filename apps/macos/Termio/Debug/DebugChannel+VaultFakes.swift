#if DEBUG
import APIKit
import Foundation
import SyncKit
import TermioCore

/// `vfake …` sharing states for screenshots. No network: they set `AccountModel` directly, mark the account ready and open the matching screen.
/// They act on the current vault, switching to the first shared vault when it is personal.
///
///     vfake members [owner|manager|viewer] [short]   Members: access (people + teams) and members in every state;
///                                        my role; `short` keeps only the team entry (members list in view)
///     vfake picker                       "Add people or teams…" with directory results (people + teams, Load more)
///     vfake verify incoming|waiting|waitingOther|code [123456]|confirm|completed|failed|ended [declined|cancelled|expired]
///     vfake incoming                     vault switcher with an incoming verification request
///     vfake waitingAccess | keyChanged   banners: pending member / granter's key changed
///     vfake ownerChanged [unknown]       notice "<name> is now the owner of <vault>"
///     vfake rotation | waitingKey | readonly | orphaned | orphanedSheet | newVault
///     vfake status synced|syncing|offline|waitingKey|access|keyChanged|rolledBack|rotating|error [pending]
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
    private static func applyFake(_ command: String, _ rest: [String], vault: Vault, model: AppModel, account: AccountModel) {
        let data = SharingFakeData.self
        let me = data.me
        switch command {
        case "members", "picker":
            let role: APIRole = command == "picker" ? .owner : APIRole(rawValue: rest.first ?? "") ?? .owner
            let ownerIsMe = role == .owner
            account.vaultInfo[vault.id] = data.vault(vault, owner: ownerIsMe ? me.userId : "u-sam", role: role, members: 7)
            account.members[vault.id] = data.members(ownerIsMe: ownerIsMe)
            let entries = data.access(ownerIsMe: ownerIsMe)
            account.access[vault.id] = rest.contains("short") ? entries.filter { $0.principalType == .team }.prefix(1).map(\.self) : entries
            if command == "picker" {
                account.directory = data.directory
                model.sharing.open(.addAccess(vault.id), account: account)
            } else {
                model.sharing.open(.members(vault.id), account: account)
            }
        case "verify":
            account.verification = fakeVerification(rest, vault: vault)
        case "incoming":
            account.verifications = APIVerifications(incoming: [data.incoming], outgoing: [])
            model.tabs.selection = .vaults
            model.overlay = .vaultSwitcher
        case "waitingAccess":
            account.vaultInfo[vault.id] = data.vault(vault, owner: "u-sam", role: .editor, state: .pending, members: 7)
            account.statuses[vault.id] = VaultSyncStatus(phase: .waitingForAccess, readOnly: true)
        case "keyChanged":
            account.vaultInfo[vault.id] = data.vault(vault, owner: "u-sam", role: .editor, members: 7)
            account.members[vault.id] = data.members(ownerIsMe: false)
            account.statuses[vault.id] = VaultSyncStatus(phase: .granterKeyChanged(userId: "u-sam"), readOnly: true, showsStaleItems: true)
        case "ownerChanged":
            account.vaultInfo[vault.id] = data.vault(vault, owner: "u-sam", role: .manager, members: 7)
            account.members[vault.id] = rest.first == "unknown" ? nil : data.members(ownerIsMe: true)
            account.announceOwnerChange(of: vault.id, to: "u-sam")
        case "rotation":
            var info = data.vault(vault, owner: me.userId, role: .owner, members: 2)
            info.rotationPending = true
            account.vaultInfo[vault.id] = info
        case "waitingKey":
            account.statuses[vault.id] = VaultSyncStatus(phase: .waitingForKey, readOnly: true, showsStaleItems: true)
            model.store.lastError = AccountCopy.describe(SyncError.waitingForKey(vault.id))
        case "readonly":
            account.vaultInfo[vault.id] = data.vault(vault, owner: "u-sam", role: .viewer, members: 3)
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
        default:
            break
        }
    }

    /// `verify <state> [arg]`: the code sheet in one state (initiator unless the state is the
    /// responder's).
    @MainActor
    private static func fakeVerification(_ words: [String], vault: Vault) -> VerificationScreen {
        let data = SharingFakeData.self
        let arg = words.count > 1 ? words[1] : nil
        let (state, status, role): (VerificationFlow.State, APIVerificationStatus, VerificationFlow.Role) =
            switch words.first ?? "code" {
            case "incoming": (.incoming, .pending, .responder)
            case "waiting": (.waitingForOther, .pending, .initiator)
            case "waitingOther": (.waitingForOther, .accepted, .responder)
            case "confirm": (.waitingForOtherConfirm, .revealed, .initiator)
            case "completed": (.completed, .completed, .initiator)
            case "failed": (.failed(.verificationRoundChanged), .revealed, .initiator)
            case "ended":
                (.ended(APIVerificationStatus(rawValue: arg ?? "") ?? .declined), APIVerificationStatus(rawValue: arg ?? "") ?? .declined,
                 .initiator)
            default: (.showCode(arg ?? "482913"), .revealed, .initiator)
            }
        return VerificationScreen(
            verification: data.verification(vault, initiator: role == .initiator, status: status), role: role, state: state
        )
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
        account.user = SharingFakeData.me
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
        account.verification = nil
        account.verifications = APIVerifications(incoming: [], outgoing: [])
        account.directory = DirectoryResults()
        account.statuses = [:]
        account.vaultInfo = [:]
        account.members = [:]
        account.access = [:]
        account.orphaned = []
        account.error = nil
        account.notice = nil
        if let restore = model.sharing.fakeRestore {
            account.mode = restore.mode
            account.state = restore.state
            account.user = restore.user
            model.sharing.fakeRestore = nil
        }
    }

    private static func fakeStatus(_ words: [String]) -> VaultSyncStatus {
        let pending = words.count > 1 ? Int(words[1]) ?? 0 : 0
        let phases: [String: VaultSyncStatus.Phase] = [
            "synced": .synced, "syncing": .syncing, "offline": .offline, "waitingKey": .waitingForKey,
            "access": .waitingForAccess, "keyChanged": .granterKeyChanged(userId: "u-sam"), "rolledBack": .keyRolledBack,
            "rotating": .rotating, "error": .error("The server answered 503."),
        ]
        let phase = phases[words.first ?? ""] ?? .synced
        let readOnly: Bool = switch phase {
        case .waitingForKey, .waitingForAccess, .granterKeyChanged, .keyRolledBack: true
        default: false
        }
        return VaultSyncStatus(phase: phase, pendingChanges: pending, readOnly: readOnly, lastSyncedAt: Date())
    }
}
#endif
