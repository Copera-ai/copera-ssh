import Foundation
import Synchronization

/// Byte counter of one job, updated synchronously from the client's progress callback (any
/// thread) and read by the queue. Decides when a snapshot is due and smooths the rate.
final class TransferMeter: Sendable {
    struct Reading: Sendable {
        var bytes: Int64
        var rate: Double
    }

    private struct State {
        var completedBytes: Int64 = 0
        var currentBytes: Int64 = 0
        var lastEmit: ContinuousClock.Instant?
        var sampleTime: ContinuousClock.Instant?
        var sampleBytes: Int64 = 0
        var rate: Double = 0
        var partialPath: String?
    }

    private let state = Mutex(State())
    private let clock = ContinuousClock()

    /// Bytes of a file that just finished count toward the base for the next file.
    func completeFile() {
        state.withLock {
            $0.completedBytes += $0.currentBytes
            $0.currentBytes = 0
        }
    }

    /// Records the running total of the current file. Returns true when a snapshot is due.
    func record(currentFileBytes: Int64, interval: Duration) -> Bool {
        let now = clock.now
        return state.withLock { state in
            state.currentBytes = currentFileBytes
            let total = state.completedBytes + currentFileBytes
            if let sampleTime = state.sampleTime {
                let elapsed = now - sampleTime
                if elapsed >= .milliseconds(250) {
                    let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                    let instant = Double(total - state.sampleBytes) / seconds
                    state.rate = state.rate == 0 ? instant : 0.7 * state.rate + 0.3 * instant
                    state.sampleTime = now
                    state.sampleBytes = total
                }
            } else {
                state.sampleTime = now
                state.sampleBytes = total
            }
            if let lastEmit = state.lastEmit, now - lastEmit < interval { return false }
            state.lastEmit = now
            return true
        }
    }

    /// Adds bytes that were not transferred (a skipped file) so totals still add up.
    func skip(bytes: Int64) {
        state.withLock { $0.completedBytes += bytes }
    }

    func reading() -> Reading {
        state.withLock { Reading(bytes: $0.completedBytes + $0.currentBytes, rate: $0.rate) }
    }

    /// The destination file being written right now (removed on cancel when the policy says so).
    var partialPath: String? {
        get { state.withLock { $0.partialPath } }
        set { state.withLock { $0.partialPath = newValue } }
    }
}
