import Darwin
import Dispatch
import Foundation
import Synchronization

/// The FIFO ssh writes its `-v` log to (`-E <fifo>`): nothing lands on disk.
///
/// The read end is opened non-blocking, and a dummy write end is held open so the reader never
/// sees EOF before ssh opens the FIFO (and ssh's open never blocks). After ssh exits, `finish`
/// drops the dummy writer and drains what is buffered; a ControlPersist master that inherited the
/// log descriptor can keep the FIFO open, so the drain stops at "nothing more to read".
final class LogPipe: Sendable {
    let path: String
    private let readFD: Int32
    private let queue = DispatchQueue(label: "termio.ssh.log")
    private let state: Mutex<State>
    private let source: any DispatchSourceRead
    private let onLine: @Sendable (String) -> Void

    private struct State {
        var dummyWriter: Int32
        var pending = Data()
        var finished = false
    }

    init(path: String, onLine: @escaping @Sendable (String) -> Void) throws(SystemError) {
        guard mkfifo(path, 0o600) == 0 else { throw .last("mkfifo") }
        let reader = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard reader >= 0 else { throw .last("open log fifo") }
        let writer = open(path, O_WRONLY | O_NONBLOCK | O_CLOEXEC)
        guard writer >= 0 else {
            close(reader)
            throw .last("open log fifo")
        }
        self.path = path
        self.onLine = onLine
        readFD = reader
        state = Mutex(State(dummyWriter: writer))
        source = DispatchSource.makeReadSource(fileDescriptor: reader, queue: queue)
        source.setEventHandler { [weak self] in self?.drain() }
        source.setCancelHandler { close(reader) }
        source.activate()
    }

    deinit {
        source.cancel()
        let writer = state.withLock { $0.dummyWriter }
        if writer >= 0 { close(writer) }
    }

    /// Delivers everything ssh wrote, then calls `completion` on the log queue.
    func finish(completion: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            state.withLock { state in
                if state.dummyWriter >= 0 { close(state.dummyWriter) }
                state.dummyWriter = -1
            }
            drain()
            flushPartialLine()
            state.withLock { $0.finished = true }
            source.cancel()
            completion()
        }
    }

    /// Runs on `queue`: reads until the pipe is empty, emitting complete lines.
    private func drain() {
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = read(readFD, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else {
                // EOF with no writer left: stop watching (otherwise the source spins).
                if count == 0, state.withLock({ $0.dummyWriter < 0 }) { source.cancel() }
                return
            }
            let lines = state.withLock { state -> [String] in
                state.pending.append(contentsOf: buffer[0 ..< count])
                var lines: [String] = []
                while let newline = state.pending.firstIndex(of: UInt8(ascii: "\n")) {
                    let line = state.pending[state.pending.startIndex ..< newline]
                    lines.append(lossyUTF8(line).trimmingCharacters(in: .controlCharacters))
                    state.pending.removeSubrange(state.pending.startIndex ... newline)
                }
                return lines
            }
            lines.forEach(onLine)
        }
    }

    private func flushPartialLine() {
        let rest = state.withLock { state -> String? in
            defer { state.pending.removeAll() }
            return state.pending.isEmpty ? nil : lossyUTF8(state.pending)
        }
        if let rest { onLine(rest) }
    }
}
