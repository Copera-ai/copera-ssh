import Foundation
import Observation
import SFTPKit
import SSHTransport
import TermioCore

/// What a remote pane holds once connected: the control connection, the SFTP client over it, and
/// the transfer queue that uses that client.
struct SFTPRemoteSession {
    let control: ControlConnection
    let client: SFTPClient
    let queue: TransferQueue
    let browser: BrowserModel
}

/// The SFTP pane's connect flow: a `ControlConnection` (stage, prompts, log, failure) followed by
/// the `sftp` subsystem over its socket. One per attempt; `cancel()` ends everything it started.
@MainActor
@Observable
final class SFTPConnector {
    enum Status: Equatable {
        case connecting
        /// No username anywhere in the host chain: ask for one (Continue & Save).
        case needsUsername
        case failed(title: String, detail: String)
    }

    private(set) var host: Host
    let broker = PromptBroker()
    private(set) var status: Status = .connecting
    private(set) var stage: SessionStage?
    private(set) var logLines: [String] = []
    var showsLogs = false
    /// An unknown host key was confirmed on this attempt (adds the host-key node to the track).
    var sawHostKeyPrompt = false
    private(set) var endpoint: String
    private(set) var keyLabel: String?

    @ObservationIgnored private let services: AppServices
    @ObservationIgnored private let makeQueue: @MainActor (SFTPClient) -> TransferQueue
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var watchers: [Task<Void, Never>] = []
    @ObservationIgnored private var control: ControlConnection?
    @ObservationIgnored private var cancelled = false

    init(host: Host, services: AppServices, makeQueue: @escaping @MainActor (SFTPClient) -> TransferQueue) {
        self.host = host
        self.services = services
        self.makeQueue = makeQueue
        endpoint = "SFTP \(host.address):\(host.port ?? EffectiveConfig.defaultPort)"
    }

    var track: ConnectionTrack {
        let waiting = broker.pending != nil || status == .needsUsername
        let stage: SessionStage? = if case .failed = status, self.stage?.failure == nil {
            .failed(.setup("SFTP"))
        } else {
            self.stage
        }
        return ConnectionTrack(stage: stage, showsHostKeyStep: sawHostKeyPrompt, waitingForUser: waiting)
    }

    /// Runs the whole flow; `onReady` receives the browsing session (already listed at home).
    func start(onReady: @escaping @MainActor (SFTPRemoteSession) -> Void) {
        reset()
        let snapshot = services.store.snapshot
        let plan = ConnectionPlan.forHost(host, in: snapshot)
        endpoint = "SFTP \(plan.address):\(plan.port)"
        keyLabel = plan.key?.label
        let request: ConnectionRequest
        do {
            request = try plan.request(keepaliveInterval: services.preferences.keepaliveInterval, prompts: broker.responder)
        } catch {
            switch error {
            case .missingUsername:
                status = .needsUsername
            case let .unreadableKey(label, reason):
                status = .failed(title: "Key \u{201C}\(label)\u{201D} could not be read", detail: reason)
            }
            return
        }
        let knownHosts = services.knownHosts
        let transport = services.transport
        let responder = broker.responder
        task = Task { [weak self] in
            if let vault = plan.vaultID { await knownHosts.route(host: plan.address, port: plan.port, to: vault) }
            do {
                let control = try await transport.openControlConnection(request, responder: responder)
                guard let self, !self.cancelled else {
                    await control.disconnect()
                    return
                }
                await self.run(control, onReady: onReady)
            } catch {
                self?.fail(error)
            }
        }
    }

    /// Saves the typed username into the host, then connects.
    func continueWithUsername(_ username: String, onReady: @escaping @MainActor (SFTPRemoteSession) -> Void) async {
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var updated = services.store.snapshot.hosts[host.id] ?? host
        updated.username = name
        await services.store.save(.host(updated))
        host = updated
        start(onReady: onReady)
    }

    /// Close / pane closed: answers open prompts, stops the task and ends ssh.
    func cancel() async {
        cancelled = true
        broker.cancelAll()
        task?.cancel()
        watchers.forEach { $0.cancel() }
        watchers.removeAll()
        if let control {
            self.control = nil
            await control.disconnect()
        }
    }

    // MARK: - Flow

    private func reset() {
        cancelled = false
        status = .connecting
        stage = nil
        logLines = []
        sawHostKeyPrompt = false
    }

    private func run(_ control: ControlConnection, onReady: @escaping @MainActor (SFTPRemoteSession) -> Void) async {
        self.control = control
        logLines = control.logLines
        watchers.append(Task { [weak self] in
            for await stage in control.stageUpdates() {
                self?.stage = stage
                if case .hostKey = stage, self?.broker.pending != nil { self?.sawHostKeyPrompt = true }
            }
        })
        watchers.append(Task { [weak self] in
            for await line in control.logUpdates() { self?.logLines.append(line) }
        })
        let final = await control.waitUntilReady()
        guard !cancelled else { return }
        guard case .shell = final else {
            broker.cancelAll() // ssh is gone, and nobody waits for the answer any more.
            stage = final
            let failure = final.failure ?? .other(exitCode: nil, lastLines: [])
            let text = ConnectionCopy.failure(failure)
            status = .failed(title: text.title, detail: text.detail)
            await control.disconnect()
            self.control = nil
            return
        }
        stage = .shell
        do {
            let client = try await SFTPClient.connect(using: OpenSSHSubsystemChannel(controlConnection: control))
            let browser = BrowserModel(fileSystem: RemoteFileSystem(client: client))
            await browser.load()
            guard !cancelled else {
                await client.close()
                return
            }
            if let error = browser.lastError, browser.path.isEmpty { throw error }
            watchers.forEach { $0.cancel() }
            watchers.removeAll()
            self.control = nil // handed over to the session
            onReady(SFTPRemoteSession(control: control, client: client, queue: makeQueue(client), browser: browser))
        } catch {
            status = .failed(title: "Could not start SFTP", detail: (error as? SFTPError)?.description ?? "\(error)")
            await control.disconnect()
            self.control = nil
        }
    }

    private func fail(_ error: any Error) {
        guard !cancelled else { return }
        let failure = (error as? SSHFailure) ?? .setup(String(describing: error))
        stage = .failed(failure)
        let text = ConnectionCopy.failure(failure)
        status = .failed(title: text.title, detail: text.detail)
    }
}
