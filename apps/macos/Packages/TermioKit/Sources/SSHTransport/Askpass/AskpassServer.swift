import Darwin
import Dispatch
import Foundation
import Synchronization

/// One line of JSON from `termio-askpass` (docs/spikes.md S1, wire format v1).
struct AskpassRequest: Codable, Sendable {
    var v: Int
    var token: String
    var prompt: String
    var hint: String?
    var parentPID: Int32
    var event: String?
}

/// One line of JSON back; `reply == nil` means cancel (the helper exits 1).
struct AskpassResponse: Codable, Sendable {
    var reply: String?
}

/// Receives prompts and events for one registered token.
typealias AskpassHandler = @Sendable (AskpassRequest) async -> String?

/// The app-wide askpass listener: a Unix socket in a 0700 directory, one random 32-byte token per
/// session. Peers must have our uid and present a registered token (compared in constant time).
/// Request bodies carry secrets: they are never logged.
final class AskpassServer: Sendable {
    let socketPath: String
    private let listenFD: Int32
    private let source: any DispatchSourceRead
    private let handlers = Mutex<[String: AskpassHandler]>([:])
    private let ioQueue = DispatchQueue(label: "termio.askpass.io", attributes: .concurrent)

    init(socketPath: String) throws(SystemError) {
        self.socketPath = socketPath
        let fd = try UnixSocket.listen(socketPath)
        listenFD = fd
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "termio.askpass.accept"))
        source.setCancelHandler {
            close(fd)
            unlink(socketPath)
        }
        source.setEventHandler { [weak self] in self?.acceptPending() }
        source.activate()
    }

    deinit { source.cancel() }

    func stop() { source.cancel() }

    /// Registers a handler and returns its fresh token (64 hex characters).
    func register(_ handler: @escaping AskpassHandler) -> String {
        let token = Secrets.randomHex(bytes: 32)
        handlers.withLock { $0[token] = handler }
        return token
    }

    func unregister(_ token: String) {
        _ = handlers.withLock { $0.removeValue(forKey: token) }
    }

    private func handler(for token: String) -> AskpassHandler? {
        handlers.withLock { table in
            // Walk every entry so the comparison time doesn't depend on which token matched.
            var found: AskpassHandler?
            for (key, value) in table where Secrets.constantTimeEqual(key, token) { found = value }
            return found
        }
    }

    private func acceptPending() {
        while true {
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else { return }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
            guard UnixSocket.peerUID(fd) == getuid() else {
                close(fd)
                continue
            }
            ioQueue.async { [weak self] in self?.serve(fd) }
        }
    }

    /// Reads the request on an IO thread, awaits the handler, writes the reply.
    private func serve(_ fd: Int32) {
        UnixSocket.setTimeout(fd, 5)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        guard let line = UnixSocket.readLine(fd),
              let request = try? JSONDecoder().decode(AskpassRequest.self, from: line),
              request.v == 1, let handler = handler(for: request.token)
        else {
            close(fd)
            return
        }
        Task.detached {
            let reply = await handler(request)
            var out = (try? JSONEncoder().encode(AskpassResponse(reply: reply))) ?? Data("{\"reply\":null}".utf8)
            out.append(UInt8(ascii: "\n"))
            // The user may take minutes to answer: the helper waits with no timeout of its own.
            try? UnixSocket.writeAll(fd, out)
            close(fd)
        }
    }
}
