import APIKit
import Foundation
import Observation
import SyncKit
import TermioCore

// MARK: Sign in, setup, recovery, sign out

extension AccountModel {
    func chooseLocalOnly() {
        mode = .localOnly
        showsSignIn = false
        error = nil
    }

    /// Welcome → sign in, or Local only → "Sign in to sync" (local items move into the account).
    func chooseSignIn() async {
        if mode == .localOnly {
            migrateLocalOnReady = await LocalVaultMigration.hasContent(local)
            showsSignIn = true
        } else {
            mode = .account
        }
        error = nil
        if registrationOpen == nil { await refreshHealth() }
    }

    /// Back from the sign-in screen to where the user came from.
    func cancelSignIn() {
        if showsSignIn { showsSignIn = false } else { mode = .undecided }
        migrateLocalOnReady = false
        error = nil
    }

    func signIn(email: String, password: String) async {
        guard let session else { return }
        await perform { try await session.signIn(email: email.trimmingCharacters(in: .whitespaces), password: password) }
    }

    func register(email: String, password: String, name: String) async {
        guard let session else { return }
        await perform {
            try await session.register(
                email: email.trimmingCharacters(in: .whitespaces), password: password,
                name: name.trimmingCharacters(in: .whitespaces)
            )
        }
    }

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
    func signOut(force: Bool = false) async {
        guard let session else { return }
        busy = true
        defer { busy = false }
        do {
            try await session.signOut(force: force)
            unsyncedOnSignOut = nil
            mode = .undecided
            user = nil
            devices = []
        } catch SyncError.unsyncedChanges(let count) {
            unsyncedOnSignOut = count
        } catch {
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
                notice = "No device is waiting for approval. Start pairing on the new Mac first."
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
