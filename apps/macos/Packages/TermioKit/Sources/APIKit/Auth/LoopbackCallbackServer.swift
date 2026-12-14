import Foundation
import Network
import Synchronization

/// One sign-in's loopback listener: `127.0.0.1`, ephemeral port, `GET /oauth/callback` only,
/// single use. Start it, put ``redirectURI`` in the authorize URL, await ``callback()``, then
/// answer the browser with ``Callback/reply(_:)``. ``stop()`` closes everything.
final class LoopbackCallbackServer: Sendable {
    /// The accepted callback. The browser waits on its connection until ``reply(_:)``.
    struct Callback: Sendable {
        let outcome: CallbackOutcome
        fileprivate let connection: NWConnection

        func reply(_ page: CallbackPage) {
            LoopbackCallbackServer.send(CallbackResponse.page(page), on: connection)
        }
    }

    /// Largest request head accepted (the callback URL is a few hundred bytes).
    static let maxHeadBytes = 16 * 1024
    /// A connection that has not sent its head by then is dropped.
    static let connectionTimeout: TimeInterval = 10

    private struct State {
        var handler: CallbackRequestHandler?
        var accepting = true
        var waiter: CheckedContinuation<Callback, any Error>?
        var result: Result<Callback, any Error>?
        var stopped = false
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "copera-oauth-loopback")
    private let state: Mutex<State>
    let port: UInt16

    /// `http://127.0.0.1:<port>/oauth/callback`.
    var redirectURI: String { "http://127.0.0.1:\(port)\(CoperaOAuth.callbackPath)" }

    private init(listener: NWListener, port: UInt16, state: String) {
        self.listener = listener
        self.port = port
        self.state = Mutex(State(handler: CallbackRequestHandler(expectedHost: "127.0.0.1:\(port)", state: state)))
    }

    /// Binds `127.0.0.1:0` and waits until the listener is ready.
    static func start(state: String) async throws -> LoopbackCallbackServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.allowLocalEndpointReuse = false
        parameters.acceptLocalOnly = true
        let listener: NWListener
        do { listener = try NWListener(using: parameters) } catch {
            throw CoperaOAuthError.listenerFailed(String(describing: error))
        }
        let queue = DispatchQueue(label: "copera-oauth-loopback-start")
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = Mutex(false)
            listener.stateUpdateHandler = { newState in
                let resume: Result<UInt16, any Error>? = switch newState {
                case .ready: listener.port.map { .success($0.rawValue) } ?? .failure(CoperaOAuthError.listenerFailed("no port"))
                case let .failed(error): .failure(CoperaOAuthError.listenerFailed(String(describing: error)))
                case .cancelled: .failure(CoperaOAuthError.listenerFailed("cancelled"))
                default: nil
                }
                guard let resume, once.withLock({ done in defer { done = true }; return !done }) else { return }
                continuation.resume(with: resume)
            }
            listener.newConnectionHandler = { $0.cancel() }
            listener.start(queue: queue)
        }
        let server = LoopbackCallbackServer(listener: listener, port: port, state: state)
        listener.stateUpdateHandler = { [weak server] newState in
            if case .failed = newState { server?.finish(.failure(CoperaOAuthError.listenerFailed("listener failed"))) }
        }
        listener.newConnectionHandler = { [weak server] connection in
            guard let server else { return connection.cancel() }
            server.accept(connection)
        }
        return server
    }

    /// The first valid callback. Throws `CancellationError` when the task is cancelled or the
    /// server stopped first.
    func callback() async throws -> Callback {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let ready: Result<Callback, any Error>? = state.withLock { state in
                    if let result = state.result { return result }
                    state.waiter = continuation
                    return nil
                }
                if let ready { continuation.resume(with: ready) }
            }
        } onCancel: {
            finish(.failure(CancellationError()))
        }
    }

    /// Stops listening; a pending ``callback()`` throws `CancellationError`.
    func stop() {
        finish(.failure(CancellationError()))
        let wasStopped = state.withLock { state in defer { state.stopped = true }; return state.stopped }
        if !wasStopped { listener.cancel() }
    }

    private func finish(_ result: Result<Callback, any Error>) {
        let waiter: CheckedContinuation<Callback, any Error>? = state.withLock { state in
            guard state.result == nil else { return nil }
            state.result = result
            state.accepting = false
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(with: result)
    }

    // MARK: Connections

    /// Set once a connection's request head has been read (the timeout then no longer applies).
    private final class HeadFlag: Sendable {
        let received = Mutex(false)
    }

    private func accept(_ connection: NWConnection) {
        let flag = HeadFlag()
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + Self.connectionTimeout) {
            if !flag.received.withLock({ $0 }) { connection.cancel() }
        }
        receive(on: connection, buffer: Data(), flag: flag)
    }

    private func receive(on connection: NWConnection, buffer: Data, flag: HeadFlag) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let head = HTTPRequestHead.parse(buffer) {
                flag.received.withLock { $0 = true }
                return handle(head, on: connection)
            }
            if buffer.count > Self.maxHeadBytes { return Self.send(CallbackResponse.empty(status: 431), on: connection) }
            if isComplete || error != nil {
                if buffer.isEmpty { return connection.cancel() }
                return Self.send(CallbackResponse.empty(status: 400), on: connection)
            }
            receive(on: connection, buffer: buffer, flag: flag)
        }
    }

    private func handle(_ head: HTTPRequestHead, on connection: NWConnection) {
        let decision: CallbackRequestHandler.Decision? = state.withLock { state in
            guard let handler = state.handler else { return nil }
            let decision = handler.decide(head, accepting: state.accepting)
            // Single use: the first valid callback closes the attempt synchronously.
            if case .accept = decision { state.accepting = false }
            return decision
        }
        switch decision {
        case nil:
            connection.cancel()
        case let .reject(status):
            let extra = status == 405 ? ["Allow: GET"] : []
            Self.send(CallbackResponse.empty(status: status, extraHeaders: extra), on: connection)
        case let .accept(outcome):
            finishAccepted(Callback(outcome: outcome, connection: connection))
        }
    }

    private func finishAccepted(_ callback: Callback) {
        let waiter: CheckedContinuation<Callback, any Error>? = state.withLock { state in
            guard state.result == nil else { return nil }
            state.result = .success(callback)
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(returning: callback)
    }

    fileprivate static func send(_ data: Data, on connection: NWConnection) {
        connection.send(content: data, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }
}
