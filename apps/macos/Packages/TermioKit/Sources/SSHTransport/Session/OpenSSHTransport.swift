import Darwin
import Foundation
import Synchronization

/// `Transport` over the system OpenSSH (`/usr/bin/ssh -F none` + explicit options, plan §4.2 and
/// docs/spikes.md). One instance per app: it owns the askpass listener and the private agent.
public final class OpenSSHTransport: Transport, Sendable {
    public let helpers: HelperLocator
    public let paths: TransportPaths
    public let agent: SSHAgent
    public let knownHosts: any KnownHostsStore
    let sshExecutable: String
    private let askpass = Mutex<AskpassServer?>(nil)
    private let sessions = Mutex<[UUID: OpenSSHSession]>([:])

    public init(
        helpers: HelperLocator, knownHosts: any KnownHostsStore, paths: TransportPaths = .standard(),
        sshExecutable: String = "/usr/bin/ssh"
    ) {
        self.helpers = helpers
        self.knownHosts = knownHosts
        self.paths = paths
        self.sshExecutable = sshExecutable
        agent = SSHAgent(socketPath: paths.agentSocket)
        sweepStaleArtifacts()
    }

    /// Cleans up after a previous run that was killed (also run by `init`). Never signals a
    /// process; returns the paths removed.
    @discardableResult
    public func sweepStaleArtifacts() -> [String] {
        paths.sweepStaleArtifacts()
    }

    /// Sessions that have not ended yet.
    public var liveSessions: [OpenSSHSession] { sessions.withLock { Array($0.values) } }

    public func connect(_ request: ConnectionRequest) async throws(SSHFailure) -> any Session {
        try await open(request)
    }

    /// Same as `connect`, typed.
    public func open(_ request: ConnectionRequest) async throws(SSHFailure) -> OpenSSHSession {
        try await open(request, controlConnection: false)
    }

    func open(_ request: ConnectionRequest, controlConnection: Bool) async throws(SSHFailure) -> OpenSSHSession {
        guard request.jumpHosts.isEmpty else { throw .setup("jump hosts are not supported yet") }
        guard helpers.isValid else { throw .setup("helpers missing at \(helpers.askpass), \(helpers.pty)") }
        let server: AskpassServer
        let directory: String
        do {
            try paths.prepare()
            server = try askpassServer()
            directory = try paths.makeSessionDirectory()
        } catch {
            throw .setup(error.description)
        }
        do {
            return try await start(request, server: server, directory: directory, controlConnection: controlConnection)
        } catch {
            TransportPaths.remove(directory)
            throw error
        }
    }

    private func start(
        _ request: ConnectionRequest, server: AskpassServer, directory: String, controlConnection: Bool
    ) async throws(SSHFailure) -> OpenSSHSession {
        var identityFile: String?
        if let identity = request.identity {
            let key = try await unlock(identity, prompts: request.prompts)
            do {
                try await agent.add(key, lifetime: request.keyLifetime)
            } catch {
                throw .setup(error.description)
            }
            let path = directory + "/id.pub"
            // Public data; it tells ssh which agent key to offer (IdentitiesOnly).
            guard FileManager.default.createFile(
                atPath: path, contents: Data((key.publicKeyLine + "\n").utf8), attributes: [.posixPermissions: 0o600]
            ) else { throw .setup("could not write the public key file") }
            identityFile = path
        }
        let file: KnownHostsFile
        do {
            let entries = await knownHosts.entries(host: request.host, port: request.port)
            file = try KnownHostsFile.render(entries, host: request.host, port: request.port, to: directory + "/k")
        } catch {
            throw .setup(error.description)
        }
        // A control connection gets its own socket, independent of any terminal tab to the host.
        let controlKey = controlConnection ? request.controlKey + "#control-" + Secrets.randomHex(bytes: 8) : request.controlKey
        let controlPath = request.multiplexing == .off ? nil : paths.controlPath(forKey: controlKey)
        let session = OpenSSHSession(
            request: request, directory: directory, knownHosts: file, store: knownHosts, controlPath: controlPath
        )
        let token = server.register { [weak session] askpassRequest in
            await session?.handleAskpass(askpassRequest)
        }
        let logPath = directory + "/l"
        let command = SSHCommand.build(.init(
            request: request, knownHostsFile: file.path, logPath: logPath, askpass: helpers.askpass,
            askpassSocket: server.socketPath, askpassToken: token,
            agentSocket: identityFile == nil ? nil : agent.socketPath, identityFile: identityFile,
            controlPath: controlPath,
            legacyOptions: request.legacyAlgorithms ? LegacyAlgorithms.options(supported: LegacyAlgorithms.supported(ssh: sshExecutable)) : [],
            noShell: controlConnection
        ))
        let id = session.id
        sessions.withLock { $0[id] = session }
        session.onCleanup = { [weak self] in
            server.unregister(token)
            TransportPaths.remove(directory)
            _ = self?.sessions.withLock { $0.removeValue(forKey: id) }
        }
        do {
            var command = command
            command.executable = sshExecutable
            try session.start(command: command, logPath: logPath, trampoline: helpers.pty)
        } catch {
            server.unregister(token)
            sessions.withLock { $0[id] = nil }
            throw .setup(error.description)
        }
        return session
    }

    /// Decrypts an encrypted key: vault passphrase first, then up to three user attempts.
    private func unlock(_ identity: SessionIdentity, prompts: any PromptResponder) async throws(SSHFailure) -> any AgentIdentity {
        switch identity {
        case let .key(key):
            return key
        case let .encrypted(stored, unlock):
            if let stored, let key = try? unlock(stored) { return key }
            for attempt in 0 ..< 3 {
                let retry = attempt > 0 || stored != nil
                guard let passphrase = await prompts.respond(to: .passphrase(keyPath: nil, isRetry: retry)) else {
                    throw .cancelled
                }
                if let key = try? unlock(passphrase) { return key }
            }
            throw .authFailed(methods: ["publickey"])
        }
    }

    private func askpassServer() throws(SystemError) -> AskpassServer {
        try askpass.withLock { server throws(SystemError) -> AskpassServer in
            if let server { return server }
            let created = try AskpassServer(socketPath: paths.askpassSocket)
            server = created
            return created
        }
    }

    /// Vault lock: forget every key in the agent (open sessions stay connected).
    public func lock() async {
        try? await agent.removeAll()
    }

    /// App quit: end every session, stop the agent and the askpass listener.
    public func shutdown() async {
        await withTaskGroup(of: Void.self) { group in
            for session in liveSessions {
                group.addTask { await session.disconnect() }
            }
        }
        await agent.stop()
        askpass.withLock { server in
            server?.stop()
            server = nil
        }
    }
}
