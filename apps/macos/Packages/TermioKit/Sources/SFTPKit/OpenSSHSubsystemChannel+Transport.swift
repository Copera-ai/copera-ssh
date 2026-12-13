import SSHTransport

/// Adapters from SSHTransport's live connections. Both join an existing control socket
/// (`ControlMaster=no`), so no second authentication happens; when that connection goes away the
/// SFTP session ends with `SFTPError.connectionLost` / `.noConnection` ("Reconnect" in the UI).
public extension OpenSSHSubsystemChannel {
    /// Standalone SFTP pane: the connection from `OpenSSHTransport.openControlConnection(_:responder:)`.
    /// Call it after `waitUntilReady()` returns `.shell`; the pane owns `disconnect()`.
    init(controlConnection: ControlConnection) {
        self.init(
            destination: controlConnection.destination, port: controlConnection.port,
            controlPath: controlConnection.controlPath, sharing: .reuseExisting
        )
    }

    /// SFTP over a terminal tab's connection. nil when the session runs without multiplexing.
    init?(session: OpenSSHSession, request: ConnectionRequest) {
        guard let controlPath = session.controlPath, !controlPath.isEmpty else { return nil }
        self.init(
            destination: "\(request.username)@\(request.host)", port: request.port,
            controlPath: controlPath, sharing: .reuseExisting
        )
    }
}
