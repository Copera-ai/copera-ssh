#if DEBUG
import APIKit
import Foundation
import SyncKit
import TermioCore

/// Live account and sharing commands (real API; local or dev Copera only). They call the same
/// `AccountModel` methods the screens call:
///
///     acct local | acct signin | acct cancel        welcome choices / back
///     acct sso | acct ssoCancel                     "Sign in with Copera" (opens the browser) / Cancel
///     acct token <access> <refresh>                 sign in with tokens minted for a local Copera
///     acct switch                                   Settings › "Switch workspace"
///     acct setup                                    generate the recovery key (first device)
///     acct confirm                                  re-type the asked groups correctly and finish setup
///     acct recover <recovery key>                   unlock this Mac with the recovery key
///     acct pair | acct pairCancel                   new device: ask another device
///     acct approveCheck | acct approveStart | acct approve | acct deny | acct approveClose   trusted device
///     acct devices | acct revoke <device name>      Settings › Devices
///     acct rotateRecovery                           new recovery key
///     acct signout [force]
///     acct startover                                "Start over" on the local-store gate (after its confirm)
///     acct dump <path>                              write the visible state (codes included) to a file
///     share new <name> | share members | share sync | share rotate | share leave
///     share dir [query]                             search the workspace directory (people and teams)
///     share add user|team <id> [manager|editor|viewer] | share role user|team <id> <role>
///     share remove user|team <id>                   access entries of the current vault
///     share verify <email> | share verify incoming  start a check with a member / open the first incoming one
///     share accept | share match | share mismatch | share decline | share cancel | share close
///     share owner <email>                           make a member the owner (owner only)
///
/// The dump contains the recovery key while it is on screen: dev accounts only.
extension DebugChannelNSView {
    func runAccount(_ verb: String, _ arg: String, model: AppModel) -> Bool {
        guard verb == "acct" || verb == "share", let account = model.account else { return false }
        let words = arg.split(separator: " ").map(String.init)
        let command = words.first ?? ""
        let rest = Array(words.dropFirst())
        Task { @MainActor in
            if verb == "acct" { await accountCommand(command, rest, account) } else {
                await vaultCommand(command, rest, account, model: model)
            }
        }
        return true
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func accountCommand(_ command: String, _ rest: [String], _ account: AccountModel) async {
        switch command {
        case "local": account.chooseLocalOnly()
        case "signin": await account.chooseSignIn()
        case "cancel": account.cancelSignIn()
        case "sso": await account.signInWithCopera()
        case "ssoCancel": account.cancelBrowserSignIn()
        case "token" where rest.count == 2: await account.signIn(accessToken: rest[0], refreshToken: rest[1])
        case "switch": await account.signOut(thenSignIn: true)
        case "setup": await account.beginKeySetup()
        case "confirm":
            guard let recovery = account.recovery else { return }
            let groups = AccountCopy.groups(of: recovery.recoveryKey)
            await account.completeKeySetup(typed: Dictionary(uniqueKeysWithValues: recovery.groupsToConfirm.map { ($0, groups[$0]) }))
        case "recover": await account.recover(recoveryKey: rest.joined(separator: " "))
        case "pair": account.startPairing()
        case "pairCancel": await account.cancelPairing()
        case "approveCheck": await account.checkPairingRequests()
        case "approveStart": account.startApproval()
        case "approve": await account.approvePairing()
        case "deny": await account.denyPairing()
        case "approveClose": account.dismissApproval()
        case "devices": await account.loadDevices()
        case "revoke":
            if let device = account.devices.first(where: { $0.name == rest.joined(separator: " ") }) { await account.revokeDevice(device) }
        case "rotateRecovery": await account.rotateRecoveryKey()
        case "signout": await account.signOut(force: rest.first == "force")
        case "startover": await account.startOverLocalStore()
        case "dump": if let path = rest.first { dump(account, to: path) }
        default: log.error("unknown acct command: \(command, privacy: .public)")
        }
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func vaultCommand(_ command: String, _ rest: [String], _ account: AccountModel, model: AppModel) async {
        let vault = model.store.currentVaultID
        let principal = rest.first.flatMap(APIPrincipalType.init(rawValue:))
        func member(_ email: String?) async -> VaultMemberInfo? {
            await account.loadMembers(of: vault)
            return account.members[vault]?.first { $0.email == email }
        }
        switch command {
        case "new":
            if let created = await account.createSharedVault(name: rest.joined(separator: " ")) {
                await model.switchVault(to: created.id)
            }
        case "members": await account.loadMembers(of: vault)
        case "dir": await account.searchDirectory(rest.joined(separator: " "))
        case "add" where principal != nil && rest.count > 1:
            let role = rest.count > 2 ? APIRole(rawValue: rest[2]) ?? .editor : .editor
            await account.addAccess(principal ?? .user, id: rest[1], role: role, to: vault)
        case "role" where principal != nil && rest.count > 2:
            await account.loadMembers(of: vault)
            if let entry = account.access[vault]?.first(where: { $0.principalType == principal && $0.principalId == rest[1] }) {
                await account.changeAccess(entry, to: APIRole(rawValue: rest[2]) ?? .editor, in: vault)
            }
        case "remove" where principal != nil && rest.count > 1:
            await account.loadMembers(of: vault)
            if let entry = account.access[vault]?.first(where: { $0.principalType == principal && $0.principalId == rest[1] }) {
                await account.removeAccess(entry, from: vault)
            }
        case "verify" where rest.first == "incoming":
            await account.refreshVerifications()
            if let first = account.openIncomingVerifications.first { account.openVerification(first) }
        case "verify":
            if let target = await member(rest.first) { await account.startVerification(with: target.userId, in: vault) }
        case "accept": await account.acceptVerification()
        case "match": await account.verificationCodesMatch()
        case "mismatch": await account.verificationCodesDontMatch()
        case "decline": await account.declineVerification()
        case "cancel": await account.cancelVerification()
        case "close": await account.closeVerification()
        case "owner":
            if let target = await member(rest.first) { await account.transferOwnership(of: vault, to: target) }
        case "leave": await account.leave(vault)
        case "rotate": await account.rotateNow(vault)
        case "sync": await account.syncNow()
        default: log.error("unknown share command: \(command, privacy: .public)")
        }
    }

    private func dump(_ account: AccountModel, to path: String) {
        var lines: [String] = [
            "mode=\(account.mode.rawValue) state=\(account.state.map { "\($0)" } ?? "nil") gate=\(account.gate.map { "\($0)" } ?? "app")",
            "user=\(account.user?.email ?? "-") error=\(account.error ?? "-") notice=\(account.notice?.text ?? "-")",
            "recovery=\(account.recovery?.recoveryKey ?? "-") groups=\(account.recovery?.groupsToConfirm ?? [])",
            "rotatedRecovery=\(account.rotatedRecoveryKey?.recoveryKey ?? "-")",
            "pairingRequest=\(account.pairingRequest.map { "\($0)" } ?? "-") approval=\(account.pairingApproval.map { "\($0)" } ?? "-")",
            "verification=\(account.verification.map { "\($0.role)/\($0.state)/\($0.otherName)" } ?? "-")",
            "incoming=\(account.verifications.incoming.map { "\($0.initiatorName)@\($0.vaultName):\($0.status.rawValue)" }) "
                + "outgoing=\(account.verifications.outgoing.map { "\($0.responderName)@\($0.vaultName):\($0.status.rawValue)" })",
            "directory=\(account.directory.people.map(\.email)) teams=\(account.directory.teams.map(\.name))",
            "devices=\(account.devices.map { "\($0.name)\($0.current ? "*" : "")" })",
            "orphaned=\(account.orphaned.map { "\($0.vault.name):\($0.changes.count)" })",
        ]
        if let store = account.store {
            let hosts = store.snapshot.hosts.values.map(\.displayName).sorted()
            lines.append("vault=\(store.snapshot.vault.name) vaults=\(store.vaults.map(\.name)) hosts=\(hosts)")
            for vault in store.vaults {
                let status = account.statuses[vault.id]
                lines.append("status \(vault.name): \(status.map { "\($0.phase) pending=\($0.pendingChanges) ro=\($0.readOnly)" } ?? "-")")
                if let members = account.members[vault.id] {
                    let list = members.map { "\($0.email)/\($0.role.rawValue)/\($0.state.rawValue)/\($0.keyStatus)" }
                    lines.append("members \(vault.name): \(list)")
                }
                if let entries = account.access[vault.id] {
                    let list = entries.map { "\($0.principalType.rawValue):\($0.principalId)/\($0.name)/\($0.role.rawValue)" }
                    lines.append("access \(vault.name): \(list)")
                }
            }
        }
        try? lines.joined(separator: "\n").appending("\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}
#endif
