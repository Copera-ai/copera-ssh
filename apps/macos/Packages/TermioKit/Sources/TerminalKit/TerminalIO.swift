/// The byte channel a `TerminalSessionView` talks to: PTY output in, keystrokes and size out.
/// Implemented by the SSH transport adapter; tests use a fake.
public protocol TerminalIO: Sendable {
    /// PTY output; single consumer (the view). Finishes when the process ends.
    var output: AsyncStream<[UInt8]> { get }
    func write(_ bytes: [UInt8])
    func resize(cols: Int, rows: Int)
}
