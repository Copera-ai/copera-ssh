import APIKit
import AppKit
import Foundation
import Observation
import OSLog
import SyncKit
import TermioCore

// MARK: Sign in, setup, recovery, sign out

extension AccountModel {
    func chooseLocalOnly() {
        mode = .localOnly
        showsSignIn = false
        error = nil
    }

    /// "Sign in to sync" (Local only, Settings, menus): shows the sign-in screen.
    func chooseSignIn() async {
        if mode == .localOnly {
            let hasContent = await LocalVaultMigration.hasContent(local)
            migrateLocalOnReady = hasContent
            migrationJournal.update { $0.awaitsSignIn = hasContent }
            showsSignIn = true
        } else {
            mode = .account
        }
        error = nil
    }

    /// Welcome or the sign-in screen → "Sign in with Copera": opens the browser and waits for it.
    /// From Local only, the items on this Mac move into the personal vault once signed in.
    func signInWithCopera() async {
        guard let session, signInTask == nil else { return }
        if !showsSignIn, mode != .account { await chooseSignIn() }
        error = nil
        waitingForBrowser = true
        let task = Task { @MainActor [weak self] in
            do {
                try await session.signIn { url in await MainActor.run { NSWorkspace.shared.open(url) } }
            } catch is CancellationError {
                // "Cancel": back to the sign-in screen, no error.
            } catch {
                Logger(subsystem: Bundle.main.bundleIdentifier ?? "app", category: "account")
                    .error("sign-in failed: \(String(describing: error), privacy: .public)")
                self?.error = AccountCopy.describe(error)
            }
        }
        signInTask = task
        await task.value
        signInTask = nil
        waitingForBrowser = false
    }

    /// "Cancel" while waiting for the browser.
    func cancelBrowserSignIn() {
        signInTask?.cancel()
    }

    /// Back from the sign-in screen to where the user came from.
    func cancelSignIn() {
        cancelBrowserSignIn()
        if showsSignIn { showsSignIn = false } else { mode = .undecided }
        migrateLocalOnReady = false
        migrationJournal.update { $0.signInCancelled() }
        error = nil
    }

    /// "Continue": the changes of the member before are deleted.
    func continueSwitch() async {
        guard let session else { return }
        await perform {
            try await session.continueSwitch()
            migrationJournal.update { $0.cacheDeleted() }
        }
    }

    /// "Cancel": back to the sign-in screen, with nothing deleted.
    func cancelSwitch() async {
        guard let session else { return }
        await perform { try await session.cancelSwitch() }
    }

    #if DEBUG
    /// `acct token <access> <refresh>`: sign in with tokens minted elsewhere (local Copera).
    func signIn(accessToken: String, refreshToken: String) async {
        guard let session else { return }
        mode = .account
        await perform { try await session.signIn(accessToken: accessToken, refreshToken: refreshToken) }
    }
    #endif

    /// First device: generates the recovery key to show.
    func beginKeySetup() async {
        guard let session else { return }
        await perform { recovery = try await session.beginAccountSetup() }
    }

    /// `typed`: group index (0-based) → what the user re-typed.
    func completeKeySetup(typed: [Int: String]) async {
        guard let session else { return }
        let normalized = typed.mapValues { $0.trimmingCharacters(in: .whitespaces).uppercased() }
        await perform { try await session.completeAccountSetup(confirmedGroups: normalized) }
    }

    func recover(recoveryKey: String) async {
        guard let session else { return }
        await perform { try await session.recover(recoveryKey: recoveryKey) }
    }

    /// Sign out; with unsynced changes the first call only asks (`unsyncedOnSignOut`).
    /// `thenSignIn` ("Switch workspace"): sign in again right after, choosing another workspace
    /// on Copera's consent page.
    func signOut(force: Bool = false, thenSignIn: Bool = false) async {
        guard let session else { return }
        busy = true
        do {
            try await session.signOut(force: force)
            migrateLocalOnReady = false
            migrationJournal.update {
                $0.signInCancelled()
                $0.cacheDeleted()
            }
            busy = false
            unsyncedOnSignOut = nil
            switchesWorkspace = false
            user = nil
            devices = []
            if thenSignIn {
                mode = .account
                await signInWithCopera()
            } else {
                mode = .undecided
            }
        } catch SyncError.unsyncedChanges(let count) {
            busy = false
            unsyncedOnSignOut = count
            switchesWorkspace = thenSignIn
        } catch {
            busy = false
            self.error = AccountCopy.describe(error)
        }
    }

    // MARK: Devices and recovery key

    func loadDevices() async {
        guard let session else { return }
        await perform { devices = try await session.devices() }
    }

    func revokeDevice(_ device: APIDevice) async {
        guard let session else { return }
        await perform {
            try await session.revokeDevice(id: device.id)
            devices = try await session.devices()
            notice = "\(device.name) was removed."
        }
    }

    func rotateRecoveryKey() async {
        guard let session else { return }
        await perform { rotatedRecoveryKey = try await session.rotateRecoveryKey() }
        await refreshHeld()
    }

    /// The user read how the change ended.
    func acknowledgeRecoveryKeyNotice() async {
        guard let repository else { recoveryKeyNotice = nil; return }
        await perform { try await repository.acknowledgeRecoveryKeyNotice() }
        await refreshHeld()
    }

    // MARK: Pairing (new device)

    func startPairing() {
        guard let session else { return }
        let flow = session.makePairingRequest()
        requestFlow = flow
        pairingRequest = flow.state
        mirror(flow) { [weak self] flow in
            guard let self, requestFlow === flow else { return }
            pairingRequest = flow.state
        }
        flow.start()
    }

    func cancelPairing() async {
        await requestFlow?.cancel()
        requestFlow = nil
        pairingRequest = nil
    }

    // MARK: Pairing (trusted device)

    /// Shows the approval sheet for `request` (from SSE or Settings › Devices).
    func beginApproval(_ request: APIPairingRequest) {
        guard let session, approvalFlow == nil else { return }
        let flow = session.makePairingApproval(for: request)
        approvalFlow = flow
        pairingApproval = flow.state
        mirror(flow) { [weak self] flow in
            guard let self, approvalFlow === flow else { return }
            pairingApproval = flow.state
        }
    }

    func startApproval() { approvalFlow?.start() }
    func approvePairing() async { await approvalFlow?.approve() }
    func denyPairing() async { await approvalFlow?.deny() }

    func dismissApproval() {
        approvalFlow = nil
        pairingApproval = nil
        Task { await loadDevices() }
    }

    /// Settings › Devices "Approve a new device": picks up a waiting request, if any.
    func checkPairingRequests() async {
        guard let session else { return }
        await perform {
            if let request = try await session.openPairingRequests().first { beginApproval(request) } else {
                notice = .warning("No device is waiting for approval. Start pairing on the new Mac first.")
            }
        }
    }

    // MARK: Observation

    /// Calls `apply` with `object` now and after every change of its observed properties.
    func mirror<Object: AnyObject & Sendable>(_ object: Object, apply: @escaping @MainActor (Object) -> Void) {
        withObservationTracking {
            apply(object)
        } onChange: { [weak self, weak object] in
            Task { @MainActor in
                guard let self, let object else { return }
                self.mirror(object, apply: apply)
            }
        }
    }
}
