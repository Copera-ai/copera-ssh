import SSHTransport

/// Adapts an SSH session's PTY (`SSHTransport.PTYChannel`) to the terminal view.
public struct PTYChannelIO: TerminalIO {
    public let channel: any PTYChannel

    public init(_ channel: any PTYChannel) {
        self.channel = channel
    }

    public var output: AsyncStream<[UInt8]> { channel.output }
    public func write(_ bytes: [UInt8]) { channel.write(bytes) }
    public func resize(cols: Int, rows: Int) { channel.resize(cols: cols, rows: rows) }
}

extension TerminalSessionView {
    /// Binds the view to a session from `OpenSSHTransport`/`ConnectionController.onSession`.
    public func attach(session: any PTYChannel) {
        attach(PTYChannelIO(session))
    }
}
