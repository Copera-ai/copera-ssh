import Foundation
import Observation

/// UI-agnostic view model for one tab's connection: connecting screen, error view, reconnect bar.
///
/// The app shows `stage` (connecting steps, `failed` with the error), attaches `session` to the
/// terminal view when `onSession` fires, and wires the buttons to `reconnect()`,
/// `enableLegacyAlgorithmsAndRetry()` and `replaceHostKeyAndReconnect()`.
@MainActor
@Observable
public final class ConnectionController {
    public private(set) var stage: SessionStage?
    public private(set) var session: (any Session)?
    /// Seconds until the next automatic reconnect (nil when none is scheduled).
    public private(set) var reconnectCountdown: Int?
    /// Automatic attempts since the last successful authentication.
    public private(set) var attempt = 0
    /// "Show logs": the current (or last) session's ssh log.
    public private(set) var logLines: [String] = []
    public private(set) var request: ConnectionRequest
    public let policy: ReconnectPolicy

    /// Called with every new session (the terminal view attaches to it).
    @ObservationIgnored public var onSession: ((any Session) -> Void)?
    /// Called when the user enabled legacy algorithms here, so the app can save the host toggle.
    @ObservationIgnored public var onLegacyAlgorithmsEnabled: (() -> Void)?

    @ObservationIgnored private let transport: any Transport
    @ObservationIgnored private let knownHosts: (any KnownHostsStore)?
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?

    public init(transport: any Transport, request: ConnectionRequest, knownHosts: (any KnownHostsStore)? = nil, policy: ReconnectPolicy = .standard) {
        self.transport = transport
        self.request = request
        self.knownHosts = knownHosts
        self.policy = policy
    }

    public func connect() {
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectCountdown = nil
        watcher?.cancel()
        if let previous = session, !previous.stage.isFinal {
            Task { await previous.disconnect() }
        }
        stage = .resolving
        logLines = []
        let request = request
        let transport = transport
        watcher = Task { [weak self] in
            do throws(SSHFailure) {
                let session = try await transport.connect(request)
                guard let self, !Task.isCancelled else {
                    await session.disconnect()
                    return
                }
                self.session = session
                self.onSession?(session)
                await self.follow(session)
            } catch {
                self?.finish(.failed(error))
            }
        }
    }

    /// Manual reconnect (reconnect bar button): resets the automatic attempt counter.
    public func reconnect() {
        attempt = 0
        connect()
    }

    public func cancelReconnect() {
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectCountdown = nil
    }

    public func disconnect() async {
        cancelReconnect()
        await session?.disconnect()
    }

    /// From an `SSHFailure.negotiation` error view.
    public func enableLegacyAlgorithmsAndRetry() {
        request.legacyAlgorithms = true
        onLegacyAlgorithmsEnabled?()
        reconnect()
    }

    /// From the changed-host-key sheet ("Replace key and connect"): forget the stored key; the
    /// next connection asks to trust the new one.
    public func replaceHostKeyAndReconnect() async {
        if case let .failed(.hostKeyChanged(change)) = stage {
            try? await knownHosts?.remove(host: request.host, port: request.port, keyType: change.storedEntry?.keyType)
        }
        reconnect()
    }

    private func follow(_ session: any Session) async {
        let logs = Task { [weak self] in
            for await line in session.logUpdates() {
                self?.logLines.append(line)
            }
        }
        for await next in session.stageUpdates() {
            if next == .authenticated { attempt = 0 }
            if next.isFinal {
                logs.cancel()
                logLines = session.logLines
                finish(next)
                return
            }
            stage = next
        }
        logs.cancel()
    }

    private func finish(_ final: SessionStage) {
        stage = final
        guard case let .failed(failure) = final else { return }
        let next = attempt + 1
        guard policy.shouldReconnect(after: failure, attempt: next), let delay = policy.delay(forAttempt: next) else { return }
        attempt = next
        reconnectTask = Task { [weak self] in
            for await seconds in ReconnectPolicy.countdown(delay) {
                guard !Task.isCancelled else { return }
                self?.reconnectCountdown = seconds
            }
            guard !Task.isCancelled else { return }
            self?.reconnectCountdown = nil
            self?.connect()
        }
    }
}
