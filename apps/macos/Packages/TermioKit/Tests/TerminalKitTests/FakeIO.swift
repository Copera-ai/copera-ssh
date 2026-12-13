import Foundation
import Synchronization
@testable import TerminalKit

/// In-memory `TerminalIO`: tests push output with `emit`, and read back writes and resizes.
final class FakeIO: TerminalIO {
    private struct State {
        var written: [UInt8] = []
        var resizes: [(cols: Int, rows: Int)] = []
    }

    let output: AsyncStream<[UInt8]>
    private let continuation: AsyncStream<[UInt8]>.Continuation
    private let state = Mutex(State())

    init() {
        (output, continuation) = AsyncStream.makeStream(of: [UInt8].self)
    }

    func write(_ bytes: [UInt8]) {
        state.withLock { $0.written += bytes }
    }

    func resize(cols: Int, rows: Int) {
        state.withLock { $0.resizes.append((cols, rows)) }
    }

    func emit(_ text: String) { continuation.yield(Array(text.utf8)) }
    func finish() { continuation.finish() }

    var writtenText: String { String(bytes: state.withLock { $0.written }, encoding: .utf8) ?? "" }
    var resizes: [(cols: Int, rows: Int)] { state.withLock { $0.resizes } }
}

/// Polls `condition` on the main actor until it holds or `timeout` elapses.
@MainActor
func eventually(timeout: Duration = .seconds(3), _ condition: () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

extension TerminalSessionView {
    /// The visible screen, one string per row, trailing blanks trimmed.
    var visibleLines: [String] {
        terminalView.visibleRowsText(0..<terminalSize.rows).map {
            String($0.reversed().drop { $0 == " " }.reversed())
        }
    }

    var screenText: String { visibleLines.joined(separator: "\n") }
}
