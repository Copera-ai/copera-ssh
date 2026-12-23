#if DEBUG
import APIKit
import Foundation
import SyncKit

/// `fake …` account states for screenshots. They set `AccountModel` properties directly
/// (no network, invented values only):
///
///     fake welcome                      fake signin [migrate]      fake waitingBrowser
///     fake signinAgain                  fake switch [n]
///     fake recovery                     fake recoveryConfirm       fake recover
///     fake approveWaiting               fake approveCode <6 digits>  fake approveFailed
///     fake incoming <device name…>      fake confirm <6 digits> <device name…>   fake approved
///     fake signoutGuard <n>             fake devices               fake rotated [unconfirmed]
///     fake error <text…>                fake notice <text…> | warning        fake reset
///     fake localStoreUnavailable [missing|mismatch|unreadable]   (the gate only; nothing on disk)
///
/// `fake reset` puts back the real mode, state, user and devices saved by the first fake.
extension DebugChannelNSView {
    func runAccountFake(_ verb: String, _ arg: String, model: AppModel) -> Bool {
        guard verb == "fake", let account = model.account else { return false }
        let words = arg.split(separator: " ").map(String.init)
        let command = words.first ?? ""
        let rest = words.dropFirst().joined(separator: " ")
        if command != "reset" { AccountFakeBackup.saveIfNeeded(account) }
        if !AccountFakes.apply(command, rest, to: account) {
            log.error("unknown fake: \(command, privacy: .public)")
        }
        return true
    }
}

@MainActor
private enum AccountFakes {
    /// Invented, never a real key: 13 groups of 4 Crockford base32 characters.
    static let recoveryKey = "4F7K-M2QD-9XTR-H3BW-6PZN-JC8E-1VGS-YA5Q-KD0M-T7RW-3NHX-B9FE-QPZ2"
    static let rotatedKey = "8RWD-2KQX-T5MB-ZH7C-0NPF-G3YS-VE9J-6AKT-W1QM-RD4H-XB8N-C2ZP-5FTG"
    static let fakeUser = APISession(
        userId: "0000000000000000000000a1", workspaceId: "0000000000000000000000b1", workspaceName: "Northwind",
        name: "Sam Rivera", email: "sam@example.com", hasKeys: true, deviceId: "0000000000000000000000c1"
    )

    // A flat command table reads best as one switch; it is DEBUG-only test plumbing.
    // swiftlint:disable:next cyclomatic_complexity
    static func apply(_ command: String, _ rest: String, to account: AccountModel) -> Bool {
        let screen = account.screen
        switch command {
        case "welcome":
            gate(account, mode: .undecided, state: .signedOut)
        case "signin", "waitingBrowser", "signinAgain":
            gate(account, mode: .account, state: .signedOut)
            account.migrateLocalOnReady = rest == "migrate"
            account.waitingForBrowser = command == "waitingBrowser"
            account.user = command == "signinAgain" ? fakeUser : nil
        case "switch":
            gate(account, mode: .account, state: .needsSwitchConfirmation)
            account.pendingSwitch = AccountSwitch(
                email: fakeUser.email, workspaceName: fakeUser.workspaceName, unsyncedChanges: Int(rest) ?? 3
            )
        case "recovery", "recoveryConfirm":
            gate(account, mode: .account, state: .needsKeySetup)
            account.recovery = RecoveryKeyConfirmation(recoveryKey: recoveryKey, groupsToConfirm: [2, 7, 11])
            screen.recoveryStep = command == "recovery" ? .show : .confirm
            screen.savedRecoveryKey = command == "recoveryConfirm"
        case "approveWaiting": approve(account, .waitingForApprover)
        case "approveCode": approve(account, .showCode(rest.isEmpty ? "482913" : rest))
        case "approveFailed": approve(account, .failed(.pairingDenied))
        case "recover":
            approve(account, nil)
            screen.usesRecoveryKey = true
        case "incoming":
            showApp(account)
            account.pairingApproval = .incoming(deviceName: rest.isEmpty ? "Studio Mac" : rest)
        case "confirm":
            showApp(account)
            let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
            account.pairingApproval = .confirm(code: parts.first ?? "482913", deviceName: parts.count > 1 ? parts[1] : "Studio Mac")
        case "approved":
            showApp(account)
            account.pairingApproval = .approved
        case "signoutGuard": account.unsyncedOnSignOut = Int(rest) ?? 3
        case "devices":
            account.mode = .account
            account.state = .ready
            account.user = fakeUser
            account.devices = devices()
        case "rotated": account.rotatedRecoveryKey = RecoveryKeyChange(recoveryKey: rotatedKey, isConfirmed: rest != "unconfirmed")
        case "error": account.error = rest.isEmpty ? "Cannot reach the server. Check your connection." : rest
        case "notice": account.notice = rest.isEmpty ? "Recovery key copied." : AccountNotice(rest)
        case "warning": account.notice = .warning(HeldCopy.moveStopped(from: "Personal", to: "Team"))
        case "localStoreUnavailable":
            gate(account, mode: .localOnly, state: .signedOut)
            account.localStoreError = ["mismatch": .keyMismatch, "unreadable": .unreadable][rest] ?? .keyMissing
            account.fakesLocalStoreError = true
        case "reset": AccountFakeBackup.restore(account)
        default: return false
        }
        return true
    }

    /// Puts the window on a gate screen with a clean slate.
    private static func gate(_ account: AccountModel, mode: AccountModel.Mode, state: AccountState) {
        clearTransient(account)
        account.showsSignIn = false
        account.mode = mode
        account.state = state
    }

    private static func approve(_ account: AccountModel, _ request: DevicePairingRequestFlow.State?) {
        gate(account, mode: .account, state: .needsDeviceApproval)
        account.pairingRequest = request
    }

    /// Sheets need the app on screen: leave any gate for Local only.
    private static func showApp(_ account: AccountModel) {
        guard account.gate != nil else { return }
        account.showsSignIn = false
        account.mode = .localOnly
    }

    static func clearTransient(_ account: AccountModel) {
        // A fake screen replaces the waiting screen: close a pending browser sign-in's listener.
        account.cancelBrowserSignIn()
        account.error = nil
        account.notice = nil
        account.pairingRequest = nil
        account.pairingApproval = nil
        account.unsyncedOnSignOut = nil
        account.rotatedRecoveryKey = nil
        account.migrateLocalOnReady = false
        account.recovery = nil
        account.screen.reset()
    }

    private static func devices() -> [APIDevice] {
        let now = Date.now
        func iso(_ minutesAgo: Double) -> String {
            now.addingTimeInterval(-minutesAgo * 60).formatted(.iso8601)
        }
        return [
            APIDevice(id: "fake-1", name: "Sam's MacBook Air", platform: .macos, appVersion: "0.4.0", lastSeenAt: iso(0),
                      createdAt: iso(60 * 24 * 40), current: true, hasGrant: true, signedIn: true),
            APIDevice(id: "fake-2", name: "Office iMac", platform: .macos, appVersion: "0.4.0", lastSeenAt: iso(95),
                      createdAt: iso(60 * 24 * 12), current: false, hasGrant: true, signedIn: true),
            APIDevice(id: "fake-3", name: "Web browser", platform: .web, appVersion: nil, lastSeenAt: iso(60 * 24 * 3),
                      createdAt: iso(60 * 24 * 5), current: false, hasGrant: false, signedIn: true),
        ]
    }
}

/// The real account values, saved before the first fake and put back by `fake reset`.
@MainActor
private enum AccountFakeBackup {
    struct Saved {
        var mode: AccountModel.Mode
        var state: AccountState?
        var user: APISession?
        var devices: [APIDevice]
        var waitingForBrowser: Bool
        var showsSignIn: Bool
        var localStoreError: LocalVaultError?
        var fakesLocalStoreError: Bool
    }

    static var saved: Saved?

    static func saveIfNeeded(_ account: AccountModel) {
        guard saved == nil else { return }
        saved = Saved(
            mode: account.mode, state: account.state, user: account.user, devices: account.devices,
            waitingForBrowser: account.waitingForBrowser, showsSignIn: account.showsSignIn,
            localStoreError: account.localStoreError, fakesLocalStoreError: account.fakesLocalStoreError
        )
    }

    static func restore(_ account: AccountModel) {
        AccountFakes.clearTransient(account)
        guard let saved else { return }
        account.mode = saved.mode
        account.state = saved.state
        account.user = saved.user
        account.devices = saved.devices
        account.waitingForBrowser = saved.waitingForBrowser
        account.showsSignIn = saved.showsSignIn
        account.localStoreError = saved.localStoreError
        account.fakesLocalStoreError = saved.fakesLocalStoreError
        self.saved = nil
    }
}
#endif
