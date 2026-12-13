import SSHTransport

/// What the session screen needs from a connection. `ConnectionController` is the real one; DEBUG
/// builds drive the same screen with a fake (`connstate …` debug command) to capture every state.
@MainActor
protocol ConnectionDriving: AnyObject {
    var stage: SessionStage? { get }
    var logLines: [String] { get }
    var reconnectCountdown: Int? { get }
    func connect()
    func reconnect()
    func cancelReconnect()
    func disconnect() async
    func enableLegacyAlgorithmsAndRetry()
    func replaceHostKeyAndReconnect() async
}

extension ConnectionController: ConnectionDriving {}
