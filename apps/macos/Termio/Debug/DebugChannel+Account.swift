#if DEBUG
import APIKit
import Foundation
import SyncKit
import TermioCore

/// Live account and sharing commands (real API; local dev server only). They call the same
/// `AccountModel` methods the screens call:
///
///     acct local | acct signin | acct cancel        welcome choices / back
///     acct login <email> <password>                 sign in
///     acct register <email> <password> <name…>      create an account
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
///     share new <name> | vault invite <email> [viewer|editor] | vault accept | vault decline
///     share match | vault mismatch | vault close    compare codes (owner or invitee side, whichever is open)
///     share remove <email> | vault leave | vault rotate | vault sync | vault members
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
        case "login" where rest.count == 2: await account.signIn(email: rest[0], password: rest[1])
        case "register" where rest.count >= 3:
            await account.register(email: rest[0], password: rest[1], name: rest.dropFirst(2).joined(separator: " "))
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
        switch command {
        case "new":
            if let created = await account.createSharedVault(name: rest.joined(separator: " ")) {
                await model.switchVault(to: created.id)
            }
        case "invite" where !rest.isEmpty:
            let role = rest.count > 1 ? APIRole(rawValue: rest[1]) ?? .editor : .editor
            await account.invite(email: rest[0], role: role, to: vault)
        case "accept":
            if account.inviteeInvite == nil, let first = account.invites.incoming.first { account.openInvitation(first) }
            await account.acceptInvitation()
        case "decline": await account.declineInvitation()
        case "match":
            if account.ownerInvite != nil { await account.ownerCodesMatch() } else { await account.inviteeCodesMatch() }
        case "mismatch":
            if account.ownerInvite != nil { await account.ownerCodesDontMatch() } else { await account.inviteeCodesDontMatch() }
        case "close": await account.closeInvitation()
        case "members": await account.loadMembers(of: vault)
        case "remove":
            await account.loadMembers(of: vault)
            if let member = account.members[vault]?.first(where: { $0.email == rest.first }) { await account.removeMember(member, from: vault) }
        case "leave": await account.leave(vault)
        case "rotate": await account.rotateNow(vault)
        case "sync": await account.syncNow()
        default: log.error("unknown vault command: \(command, privacy: .public)")
        }
    }

    private func dump(_ account: AccountModel, to path: String) {
        var lines: [String] = [
            "mode=\(account.mode.rawValue) state=\(account.state.map { "\($0)" } ?? "nil") gate=\(account.gate.map { "\($0)" } ?? "app")",
            "user=\(account.user?.email ?? "-") error=\(account.error ?? "-") notice=\(account.notice ?? "-")",
            "recovery=\(account.recovery?.recoveryKey ?? "-") groups=\(account.recovery?.groupsToConfirm ?? [])",
            "rotatedRecovery=\(account.rotatedRecoveryKey ?? "-")",
            "pairingRequest=\(account.pairingRequest.map { "\($0)" } ?? "-") approval=\(account.pairingApproval.map { "\($0)" } ?? "-")",
            "owner=\(account.ownerInvite.map { "\($0.state)" } ?? "-") invitee=\(account.inviteeInvite.map { "\($0.state)" } ?? "-")",
            "incoming=\(account.invites.incoming.map(\.vaultName)) outgoing=\(account.invites.outgoing.map(\.inviteeEmail))",
            "devices=\(account.devices.map { "\($0.name)\($0.current ? "*" : "")" })",
            "orphaned=\(account.orphaned.map { "\($0.vault.name):\($0.items.count)" })",
        ]
        if let store = account.store {
            let hosts = store.snapshot.hosts.values.map(\.displayName).sorted()
            lines.append("vault=\(store.snapshot.vault.name) vaults=\(store.vaults.map(\.name)) hosts=\(hosts)")
            for vault in store.vaults {
                let status = account.statuses[vault.id]
                lines.append("status \(vault.name): \(status.map { "\($0.phase) pending=\($0.pendingChanges) ro=\($0.readOnly)" } ?? "-")")
                if let members = account.members[vault.id] {
                    lines.append("members \(vault.name): \(members.map { "\($0.email)/\($0.role.rawValue)/\($0.keyStatus)" })")
                }
            }
        }
        try? lines.joined(separator: "\n").appending("\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}
#endif
