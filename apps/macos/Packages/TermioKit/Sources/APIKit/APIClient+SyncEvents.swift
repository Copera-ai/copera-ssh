import Foundation
import Synchronization

/// Timings of the `/events` loop (injectable so tests run fast).
struct SyncEventsTiming: Sendable {
    /// First reconnect delay; doubles per failed attempt, reset after a connect.
    var initialBackoff: Duration = .seconds(1)
    var maxBackoff: Duration = .seconds(30)
    /// ± fraction applied to every delay.
    var jitter = 0.2
    /// No byte for this long (the server pings every 25 s) drops the stream.
    var idleTimeout: Duration = .seconds(60)
    /// How often the idle watchdog checks.
    var watchdogInterval: Duration = .seconds(5)
    /// A stream that stayed open at least this long resets the backoff when it ends. One the server
    /// closes sooner (e.g. too many open streams for this member) keeps backing off, so a refused
    /// reconnect never loops tightly.
    var stableConnection: Duration = .seconds(30)
}

extension APIClient {
    public func syncEvents() -> AsyncStream<SyncEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: SyncEvent.self, bufferingPolicy: .unbounded)
        let task = Task { [self] in
            await runSyncEvents(continuation)
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    private enum Attempt {
        /// The stream was open (HTTP 200) for `lasted` and then ended or went idle.
        case ended(retryMilliseconds: Int?, lasted: Duration)
        /// HTTP 401 with this access token.
        case unauthorized(accessToken: String)
        /// No HTTP answer or another status: back off (at least `retryAfter` when the server says).
        case failed(retryAfter: Duration?)
        /// Not configured or signed out: stop for good.
        case stop
    }

    private func runSyncEvents(_ continuation: AsyncStream<SyncEvent>.Continuation) async {
        var backoff = timing.initialBackoff
        var serverRetry: Duration = .zero
        var refreshedSinceConnect = false
        while !Task.isCancelled {
            switch await connectSyncEvents(continuation) {
            case .stop:
                return
            case let .ended(retryMilliseconds, lasted):
                if let retryMilliseconds { serverRetry = .milliseconds(retryMilliseconds) }
                continuation.yield(.disconnected)
                if lasted >= timing.stableConnection { backoff = timing.initialBackoff }
                refreshedSinceConnect = false
            case let .unauthorized(accessToken):
                do {
                    _ = try await refresher.refresh(after: accessToken)
                    // Reconnect at once after the first refresh; back off if 401s repeat.
                    if !refreshedSinceConnect {
                        refreshedSinceConnect = true
                        continue
                    }
                } catch APIClientError.notSignedIn {
                    return
                } catch {
                    // Transient refresh failure: back off and try again.
                }
            case let .failed(retryAfter):
                if let retryAfter {
                    try? await Task.sleep(for: jittered(max(backoff, retryAfter)))
                    backoff = min(backoff * 2, timing.maxBackoff)
                    continue
                }
            }
            try? await Task.sleep(for: jittered(max(backoff, serverRetry)))
            backoff = min(backoff * 2, timing.maxBackoff)
        }
    }

    private func jittered(_ delay: Duration) -> Duration {
        guard timing.jitter > 0 else { return delay }
        return delay * Double.random(in: (1 - timing.jitter)...(1 + timing.jitter))
    }

    private func connectSyncEvents(_ continuation: AsyncStream<SyncEvent>.Continuation) async -> Attempt {
        guard let baseURL = configuration.baseURL else { return .stop }
        // The server ends the stream when the access token expires: reconnect with a fresh one.
        let tokens: AuthTokens
        do { tokens = try await refresher.validTokens() } catch APIClientError.notSignedIn { return .stop } catch {
            return .failed(retryAfter: nil)
        }
        var request = Request.get("events").urlRequest(baseURL: baseURL)
        request.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        // The idle watchdog below bounds silence; never let URLSession cut the stream.
        request.timeoutInterval = 60 * 60 * 24

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request, delegate: RequestGuard())
        } catch {
            return .failed(retryAfter: nil)
        }
        guard let http = response as? HTTPURLResponse else { return .failed(retryAfter: nil) }
        if http.statusCode == 401 { return .unauthorized(accessToken: tokens.accessToken) }
        guard http.statusCode == 200 else {
            let seconds = http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            return .failed(retryAfter: seconds.map { .seconds(min(max($0, 0), 300)) })
        }

        continuation.yield(.connected)
        let openedAt = ContinuousClock.now
        let lastActivity = Mutex(ContinuousClock.now)
        let retry = Mutex<Int?>(nil)
        let timing = timing
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                var parser = ServerSentEventParser()
                do {
                    for try await byte in bytes {
                        lastActivity.withLock { $0 = .now }
                        if let event = parser.consume(byte), let mapped = Self.syncEvent(from: event) {
                            continuation.yield(mapped)
                        }
                        if let ms = parser.retryMilliseconds { retry.withLock { $0 = ms } }
                    }
                } catch {
                    // Dropped connection or cancellation: reconnect decides.
                }
            }
            group.addTask {
                while !Task.isCancelled {
                    try? await Task.sleep(for: timing.watchdogInterval)
                    let idle = ContinuousClock.now - lastActivity.withLock { $0 }
                    if idle >= timing.idleTimeout { return }
                }
            }
            await group.next()
            group.cancelAll()
        }
        return .ended(retryMilliseconds: retry.withLock { $0 }, lasted: ContinuousClock.now - openedAt)
    }

    /// Maps a raw SSE event; `nil` for unknown events and undecodable data.
    static func syncEvent(from event: ServerSentEvent) -> SyncEvent? {
        let data = Data(event.data.utf8)
        let decoder = JSONDecoder()
        switch event.event {
        case "vault":
            struct Payload: Decodable { var vaultId: String; var changeSeq: Int }
            guard let payload = try? decoder.decode(Payload.self, from: data) else { return nil }
            return .vault(vaultId: payload.vaultId, changeSeq: payload.changeSeq)
        case "membership":
            struct Payload: Decodable { var vaultId: String; var reason: APIMembershipReason; var userId: String? }
            guard let payload = try? decoder.decode(Payload.self, from: data) else { return nil }
            return .membership(vaultId: payload.vaultId, reason: payload.reason, userId: payload.userId)
        case "verification":
            struct Payload: Decodable { var id: String; var vaultId: String; var status: APIVerificationStatus; var round: Int }
            guard let payload = try? decoder.decode(Payload.self, from: data) else { return nil }
            return .verification(id: payload.id, vaultId: payload.vaultId, status: payload.status, round: payload.round)
        case "pairing":
            guard let payload = try? decoder.decode(APIPairingRequest.self, from: data) else { return nil }
            return .pairing(payload)
        default:
            return nil
        }
    }
}
