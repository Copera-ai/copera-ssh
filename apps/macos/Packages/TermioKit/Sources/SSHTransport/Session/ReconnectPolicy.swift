import Foundation

/// Exponential backoff for automatic reconnects after a transient failure (network drop,
/// keepalive timeout). Credential and trust failures never reconnect on their own.
public struct ReconnectPolicy: Sendable, Equatable {
    public var initialDelay: Duration
    public var multiplier: Double
    public var maxDelay: Duration
    /// Automatic attempts before giving up (the manual "Reconnect" button always works).
    public var maxAttempts: Int

    public init(initialDelay: Duration = .seconds(2), multiplier: Double = 2, maxDelay: Duration = .seconds(60), maxAttempts: Int = 5) {
        self.initialDelay = initialDelay
        self.multiplier = multiplier
        self.maxDelay = maxDelay
        self.maxAttempts = maxAttempts
    }

    public static let standard = ReconnectPolicy()
    public static let never = ReconnectPolicy(maxAttempts: 0)

    /// Delay before automatic attempt `attempt` (1-based); nil once attempts are exhausted.
    public func delay(forAttempt attempt: Int) -> Duration? {
        guard attempt >= 1, attempt <= maxAttempts else { return nil }
        let seconds = Double(initialDelay.components.seconds) + Double(initialDelay.components.attoseconds) / 1e18
        let scaled = seconds * pow(multiplier, Double(attempt - 1))
        let capped = min(scaled, Double(maxDelay.components.seconds))
        return .milliseconds(Int64((capped * 1000).rounded()))
    }

    public func shouldReconnect(after failure: SSHFailure, attempt: Int) -> Bool {
        failure.isTransient && delay(forAttempt: attempt) != nil
    }

    /// Whole seconds remaining, counting down to 0 (for "Reconnecting in 5s…").
    public static func countdown(_ delay: Duration, clock: some Clock<Duration> = ContinuousClock()) -> AsyncStream<Int> {
        AsyncStream { continuation in
            let task = Task {
                var remaining = Int((Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18).rounded(.up))
                while remaining > 0, !Task.isCancelled {
                    continuation.yield(remaining)
                    try? await clock.sleep(for: .seconds(1))
                    remaining -= 1
                }
                if !Task.isCancelled { continuation.yield(0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
