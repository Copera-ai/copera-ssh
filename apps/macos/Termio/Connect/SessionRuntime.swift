import AppKit
import Observation
import SSHTransport
import TerminalKit
import TermioCore

/// One session tab's live state: the connection plan, the prompt broker, the connection driver
/// and a terminal view that outlives tab switches (scrollback survives reconnects).
@MainActor
@Observable
final class SessionRuntime {
    let tabID: UUID
    let target: SessionTarget
    let broker = PromptBroker()
    /// Created once; re-parented by `TerminalContainer` whenever the tab is shown.
    @ObservationIgnored let terminal: TerminalSessionView

    private(set) var plan: ConnectionPlan?
    /// Set when the plan could not produce a request (missing username, unreadable key).
    private(set) var problem: ConnectionPlan.Problem?
    /// A shell was reached at least once: the terminal is shown from then on.
    private(set) var hadShell = false
    /// An unknown host key was confirmed during the current attempt (track shows its node).
    private(set) var askedHostKey = false
    private(set) var driver: (any ConnectionDriving)?
    var showsLogs = false
    /// The user closed the disconnected toast with its X.
    var toastDismissed = false

    var stage: SessionStage? { driver?.stage }
    var logLines: [String] { driver?.logLines ?? [] }
    var reconnectCountdown: Int? { driver?.reconnectCountdown }

    /// Builds a fresh plan from the vault (Start over picks up host edits).
    @ObservationIgnored var planProvider: () -> ConnectionPlan?
    @ObservationIgnored var onStateChange: ((SessionState) -> Void)?
    /// `exit` in the shell: the tab closes.
    @ObservationIgnored var onCleanExit: (() -> Void)?
    @ObservationIgnored var onSaveUsername: ((String) -> Void)?
    @ObservationIgnored var onSavePassword: ((String) -> Void)? {
        didSet { broker.onSavePassword = onSavePassword }
    }

    @ObservationIgnored var onLegacyAlgorithmsEnabled: (() -> Void)?
    @ObservationIgnored private let services: AppServices?
    @ObservationIgnored private var lastReported: SessionState?
    /// Bumped per `observe()` chain so a replaced chain stops re-arming.
    @ObservationIgnored private var observation = 0

    init(tabID: UUID, target: SessionTarget, services: AppServices?, appearance: TerminalAppearance,
         planProvider: @escaping () -> ConnectionPlan?) {
        self.tabID = tabID
        self.target = target
        self.services = services
        self.planProvider = planProvider
        terminal = TerminalSessionView(appearance: appearance)
    }

    var canSavePassword: Bool { plan?.hostID != nil }
    var isQuickConnect: Bool { plan?.hostID == nil }

    // MARK: Lifecycle

    /// (Re)starts from a fresh plan with a new controller.
    func start() {
        broker.cancelAll()
        problem = nil
        askedHostKey = false
        toastDismissed = false
        guard var next = planProvider() ?? plan else {
            problem = .unreadableKey(label: "", reason: "This host is no longer in the vault.")
            report()
            return
        }
        if let current = plan, current.username.nonBlank != nil, next.username.nonBlank == nil, next.hostID == nil {
            next.username = current.username
        }
        plan = next
        connect(with: next)
    }

    /// Continue / Continue & Save on the missing-username form.
    func provideUsername(_ name: String, save: Bool) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, var plan else { return }
        if save { onSaveUsername?(trimmed) }
        plan.username = trimmed
        self.plan = plan
        problem = nil
        connect(with: plan)
    }

    func close() {
        broker.cancelAll()
        let driver = driver
        self.driver = nil
        terminal.detach()
        Task { await driver?.disconnect() }
    }

    private func connect(with plan: ConnectionPlan) {
        guard let services else { return }
        let size = terminal.terminalSize
        let request: ConnectionRequest
        do {
            request = try plan.request(
                keepaliveInterval: services.preferences.keepaliveInterval,
                terminal: TerminalSettings(cols: max(size.cols, 20), rows: max(size.rows, 5)),
                prompts: broker.responder
            )
        } catch {
            problem = error
            report()
            return
        }
        let old = driver
        Task { await old?.disconnect() }
        let controller = ConnectionController(transport: services.transport, request: request, knownHosts: services.knownHosts)
        controller.onSession = { [weak self] session in self?.terminal.attach(session: session) }
        controller.onLegacyAlgorithmsEnabled = { [weak self] in self?.onLegacyAlgorithmsEnabled?() }
        driver = controller
        observe()
        if let vault = plan.vaultID {
            let store = services.knownHosts
            Task {
                await store.route(host: plan.address, port: plan.port, to: vault)
                controller.connect()
            }
        } else {
            controller.connect()
        }
    }

    // MARK: Driver actions (buttons)

    func reconnect() {
        askedHostKey = false
        toastDismissed = false
        driver?.reconnect()
    }

    func enableLegacyAndRetry() {
        askedHostKey = false
        driver?.enableLegacyAlgorithmsAndRetry()
    }

    func replaceHostKeyAndReconnect() {
        askedHostKey = false
        let driver = driver
        Task { await driver?.replaceHostKeyAndReconnect() }
    }

    func cancelReconnect() { driver?.cancelReconnect() }

    // MARK: Observation

    /// Follows the driver's stage and the broker's questions (re-armed after each change).
    private func observe() {
        observation += 1
        track(observation)
        changed()
    }

    private func track(_ generation: Int) {
        withObservationTracking {
            _ = driver?.stage
            _ = broker.pending
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, generation == self.observation else { return }
                self.changed()
                self.track(generation)
            }
        }
    }

    private func changed() {
        if case .hostKey = broker.pending?.question { askedHostKey = true }
        // ssh is gone, and nobody waits for the answer any more.
        if broker.pending != nil, driver?.stage?.isFinal == true { broker.cancelAll() }
        if case .shell = stage { hadShell = true }
        report()
        if hadShell, case .closed = stage { onCleanExit?() }
    }

    private func report() {
        let state = SessionStateMapping.state(stage: stage, hadShell: hadShell, problem: problem != nil && problem != .missingUsername)
        guard state != lastReported else { return }
        lastReported = state
        onStateChange?(state)
    }

    #if DEBUG
    /// Debug: show the screen driven by a fake connection (no ssh).
    func installForDebug(driver: any ConnectionDriving, plan: ConnectionPlan, problem: ConnectionPlan.Problem? = nil, hadShell: Bool = false) {
        self.plan = plan
        self.problem = problem
        self.hadShell = hadShell
        self.driver = driver
        observe()
    }
    #endif
}
