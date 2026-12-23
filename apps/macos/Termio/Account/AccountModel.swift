import APIKit
import Foundation
import Observation
import OSLog
import SyncKit
import TermioCore
import VaultCrypto

/// The account as the UI sees it: which screen to show, the running flows (pairing, verification)
/// mirrored into plain state, vault sync status and sharing data. Screens read these properties
/// and call the methods; DEBUG automation sets the same properties to capture every state
/// without a server.
@MainActor
@Observable
final class AccountModel {
    /// How this Mac stores vaults.
    enum Mode: String, Equatable {
        /// First launch: choose between an account and "Local only".
        case undecided
        /// Signed out, vaults encrypted on this Mac only (`LocalVaultRepository`).
        case localOnly
        /// An account (any `AccountState`).
        case account
    }

    // MARK: Wiring

    let profile: AppProfile
    let router: RoutingVaultRepository
    /// Opens the "Local only" store (again after a wipe or "Start over").
    @ObservationIgnored let localStore: LocalStoreFactory
    /// The "Local only" backend: the vaults on this Mac (DEBUG: may be the in-memory demo data).
    @ObservationIgnored var local: any LocalVaults
    /// Why the vaults on this Mac could not be opened (`local` is then an empty in-memory store).
    var localStoreError: LocalVaultError?
    @ObservationIgnored weak var store: VaultStore?
    /// nil when the bundle has no API base URL (the account UI says sync is not configured).
    @ObservationIgnored private(set) var session: AccountSession?
    @ObservationIgnored private(set) var repository: SyncedVaultRepository?

    // MARK: Account state

    var mode: Mode = .undecided {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey) }
    }

    /// nil while restoring on launch.
    var state: AccountState?
    /// In `.needsSwitchConfirmation`: what signing in as someone else would delete.
    var pendingSwitch: AccountSwitch?
    /// The signed-in Copera member and workspace (kept after the grant dies, for "sign in again").
    var user: APISession?
    /// "Sign in with Copera" is waiting for the browser (the gate shows "Waiting for your browser").
    var waitingForBrowser = false
    /// An operation is running (buttons show a spinner, inputs are disabled).
    var busy = false
    /// The last error, worded for the screen that caused it.
    var error: String?
    /// Transient confirmation ("Copied", "Device removed"), or a warning.
    var notice: AccountNotice?
    /// The sign-in sheet is shown over Local only mode ("Sign in to sync").
    var showsSignIn = false
    /// "Sign in to sync" was chosen with items on this Mac: they move once the account is ready.
    var migrateLocalOnReady = false
    /// Items of this Mac that did not reach the account; they stay on this Mac.
    var moveProblem: MoveProblem?

    // MARK: Setup, recovery, pairing

    /// First device: the key to show and the groups to re-type.
    var recovery: RecoveryKeyConfirmation?
    /// New device waiting for approval (nil = choose pairing or recovery key).
    var pairingRequest: DevicePairingRequestFlow.State?
    /// Trusted device answering a request.
    var pairingApproval: DevicePairingApprovalFlow.State?
    /// Settings › Account: the new recovery key after a rotation (shown once).
    var rotatedRecoveryKey: RecoveryKeyChange?
    /// A change of the recovery key whose answer was lost: not settled yet, or how it ended.
    var recoveryKeyNotice: RecoveryKeyNotice?
    var devices: [APIDevice] = []
    /// `signOut` refused with N unsynced changes: ask before forcing.
    var unsyncedOnSignOut: Int?
    /// The refused sign-out was "Switch workspace" (sign in again after forcing).
    var switchesWorkspace = false
    /// Sub-steps of the account screens (recovery confirm step, recovery-key form).
    @ObservationIgnored let screen = AccountScreenState()

    // MARK: Vaults and sharing

    var statuses: [VaultID: VaultSyncStatus] = [:]
    var vaultInfo: [VaultID: APIVault] = [:]
    /// The people computed from the access entries (owner first), per vault, loaded by Members.
    var members: [VaultID: [VaultMemberInfo]] = [:]
    /// The access principals (people and teams with a role), per vault, loaded by Members.
    var access: [VaultID: [APIAccessEntry]] = [:]
    /// Workspace people and teams for "Add people or teams…".
    var directory = DirectoryResults()
    /// Security-code checks with other members (incoming shown in the vault switcher).
    var verifications = APIVerifications(incoming: [], outgoing: [])
    /// The verification on screen (mirrors `verificationFlow`).
    var verification: VerificationScreen?
    /// Local changes that wait for a person, per vault.
    var orphaned: [OrphanedChanges] = []
    /// Items that do not open on this Mac, per vault (vaults without any are absent).
    var unreadable: [VaultID: [UnreadableItem]] = [:]

    // MARK: Private

    /// Moves what is on this Mac into the account; nil while nobody is signed in.
    @ObservationIgnored var localMove: LocalVaultMove?
    @ObservationIgnored var isMoving = false
    @ObservationIgnored var movesAgain = false
    @ObservationIgnored var requestFlow: DevicePairingRequestFlow?
    @ObservationIgnored var approvalFlow: DevicePairingApprovalFlow?
    @ObservationIgnored var verificationFlow: VerificationFlow?
    @ObservationIgnored private var stateListener: Task<Void, Never>?
    @ObservationIgnored var notificationListener: Task<Void, Never>?
    /// The running browser sign-in (cancelled by "Cancel").
    @ObservationIgnored var signInTask: Task<Void, Never>?
    @ObservationIgnored private var activeRepositoryID: ObjectIdentifier?

    private static var modeKey: String { "account.mode" + (AppProfile.current.name.map { ".\($0)" } ?? "") }

    #if DEBUG
    /// `fake localStoreUnavailable`: "Start over" only dismisses the gate (nothing on disk).
    @ObservationIgnored var fakesLocalStoreError = false
    #endif

    /// Opens the "Local only" store; when it cannot be opened, starts on an empty in-memory one
    /// and records why (nothing is deleted).
    init(profile: AppProfile = .current, localStore: LocalStoreFactory) {
        self.profile = profile
        self.localStore = localStore
        let opened = localStore.openOrFallback()
        local = opened.store
        localStoreError = opened.error
        router = RoutingVaultRepository(opened.store)
        if let error = opened.error {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "app", category: "account")
                .error("local vaults unavailable: \(String(describing: error), privacy: .public)")
        }
        let configuration = APIConfiguration.fromBundle()
        if configuration.baseURL != nil {
            // Copera rejected the refresh token: stop syncing, keep keys and cache (§5.5).
            let revoked = GrantRevokedRelay()
            let api = APIClient(configuration: configuration, tokenStore: profile.tokenStore) { revoked.fire() }
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            let session = AccountSession(
                api: api, keyStore: profile.keyStore,
                options: .init(cacheDirectory: profile.cacheDirectory, deviceName: profile.deviceName, appVersion: version)
            )
            revoked.session = session
            self.session = session
        }
        mode = Mode(rawValue: UserDefaults.standard.string(forKey: Self.modeKey) ?? "") ?? .undecided
    }

    var isConfigured: Bool { session != nil }
    var isReady: Bool { mode == .account && state == .ready }

    /// What the window shows instead of the app (nil = the app).
    var gate: AccountGate? {
        if state == .needsSwitchConfirmation { return .confirmSwitch }
        switch mode {
        case .undecided:
            if state == nil { return .loading }
            return localStoreError != nil ? .localStoreUnavailable : .welcome
        case .localOnly:
            if showsSignIn { return .signIn }
            return localStoreError != nil ? .localStoreUnavailable : nil
        case .account:
            switch state {
            case .none: return .loading
            case .signedOut: return .signIn
            case .needsSwitchConfirmation: return .confirmSwitch
            case .needsKeySetup: return .recoveryKey
            case .needsDeviceApproval: return .approveDevice
            case .ready: return nil
            }
        }
    }

    // MARK: Launch

    /// Restores the account (offline when possible) and follows its state.
    func start() async {
        guard let session else {
            if mode == .undecided { mode = .localOnly }
            state = .signedOut
            return
        }
        let updates = await session.updates()
        stateListener = Task { [weak self] in
            for await next in updates { await self?.apply(next) }
        }
        do { try await session.restore() } catch {
            self.error = AccountCopy.describe(error)
            state = .signedOut
        }
    }

    private func apply(_ next: AccountState) async {
        let previous = state
        pendingSwitch = await session?.pendingSwitch
        state = next
        user = await session?.user
        if next != .signedOut, next != .needsSwitchConfirmation, mode != .account { mode = .account }
        if next == .ready { await attachRepository() }
        if previous == .ready, next != .ready { await detachRepository() }
        if next != .needsDeviceApproval { requestFlow = nil; if pairingRequest != .approved { pairingRequest = nil } }
        if next != .needsKeySetup { recovery = nil }
    }

    /// The account is unlocked: the vault store now reads the synced vaults.
    private func attachRepository() async {
        guard let repository = await session?.repository else { return }
        guard activeRepositoryID != ObjectIdentifier(repository) else { return }
        activeRepositoryID = ObjectIdentifier(repository)
        self.repository = repository
        showsSignIn = false
        await router.use(repository)
        await store?.start()
        listenToNotifications(repository)
        await refreshVaults()
        await beginLocalMove(into: repository)
    }

    private func detachRepository() async {
        notificationListener?.cancel()
        notificationListener = nil
        repository = nil
        activeRepositoryID = nil
        localMove = nil
        moveProblem = nil
        statuses = [:]
        vaultInfo = [:]
        members = [:]
        access = [:]
        directory = DirectoryResults()
        verifications = APIVerifications(incoming: [], outgoing: [])
        verificationFlow?.stop()
        verificationFlow = nil
        verification = nil
        orphaned = []
        unreadable = [:]
        recoveryKeyNotice = nil
        await router.use(local)
        await store?.start()
    }

    // MARK: Helpers

    /// Runs an action with `busy` set; errors land in `error` (worded by `AccountCopy`).
    func perform(_ action: () async throws -> Void) async {
        busy = true
        error = nil
        defer { busy = false }
        do { try await action() } catch {
            // Error values carry codes and messages, never passwords, keys or tokens.
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "app", category: "account")
                .error("account action failed: \(String(describing: error), privacy: .public)")
            self.error = AccountCopy.describe(error)
        }
    }
}

/// Full-window account screens (the app is hidden behind them).
enum AccountGate: Equatable {
    case loading
    /// First launch: sign in with Copera or use Local only.
    case welcome
    case signIn
    /// Someone else signed in and changes of the member before them were not synced.
    case confirmSwitch
    /// First device: show and confirm the recovery key.
    case recoveryKey
    /// New device: approve from another device or use the recovery key.
    case approveDevice
    /// The vaults on this Mac cannot be opened (`localStoreError`): sign in or start over.
    case localStoreUnavailable
}

/// Forwards the API client's "grant is dead" callback to the session created after it.
private final class GrantRevokedRelay: @unchecked Sendable {
    // Written once on the main actor before any request can run, read from any thread after.
    nonisolated(unsafe) weak var session: AccountSession?

    func fire() {
        guard let session else { return }
        Task { await session.grantRevoked() }
    }
}
