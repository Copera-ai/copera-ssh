/// SFTP v3 client, transfer queue and the UI-agnostic browser model (Phase 8).
///
/// - `SFTPClient` speaks SFTP v3 over any `SFTPByteStream` (see `SFTPChannelProvider`).
/// - `OpenSSHSubsystemChannel` spawns `/usr/bin/ssh -s <dest> sftp` over a ControlMaster socket.
/// - `TransferQueue` runs uploads and downloads (files and directories) with progress and conflicts.
/// - `LocalFileSystem` / `RemoteFileSystem` list both panes as `FileEntry` values.
/// - `BrowserModel` is the observable pane state the SFTP views bind to.
public enum SFTPKit {
    public static let moduleName = "SFTPKit"
}
