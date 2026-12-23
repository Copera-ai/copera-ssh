import Foundation

/// An extension pair from the server's VERSION packet.
public struct SFTPExtension: Sendable, Equatable {
    public var name: String
    public var data: String
}

/// One SFTP v3 session over a byte stream.
///
/// The actor owns the request-id counter and the table of pending continuations. Packet encoding
/// and decoding run in `nonisolated` methods on the caller's task; the actor is only touched to
/// "register + enqueue" and to "look up + resume", so many requests can be in flight at once.
public actor SFTPClient {
    let stream: any SFTPByteStream
    private var pending: [UInt32: CheckedContinuation<RawPacket, any Error>] = [:]
    private var nextID: UInt32 = 1
    private var failure: SFTPError?
    private var versionWaiter: CheckedContinuation<RawPacket, any Error>?
    private var closeWaiters: [CheckedContinuation<Void, Never>] = []
    public private(set) var serverVersion: UInt32 = 0
    public private(set) var extensions: [SFTPExtension] = []
    /// Whether this server's files can be replaced by renaming over them. Asked once.
    var replacesByRename: Bool?
    /// Whether the user's folder is on a drive, as on Windows. Asked once.
    var startsInDrive: Bool?
    /// What this server says of a folder when asked where it leads. Asked once.
    var answerForFolder: UInt32?
    /// `limits@openssh.com`, when offered. Transfers clamp their chunk size to it.
    public private(set) var limits: SFTPLimits?

    private init(stream: any SFTPByteStream) {
        self.stream = stream
    }

    /// Opens a channel from `provider` and performs INIT/VERSION (+ `limits@openssh.com`).
    public static func connect(using provider: any SFTPChannelProvider) async throws -> SFTPClient {
        try await connect(stream: provider.openSFTPChannel())
    }

    /// Runs the handshake over an already open stream.
    public static func connect(stream: any SFTPByteStream) async throws -> SFTPClient {
        let client = SFTPClient(stream: stream)
        await client.startReading()
        do {
            try await client.handshake()
        } catch {
            stream.terminate()
            throw error
        }
        return client
    }

    public func hasExtension(_ name: String) -> Bool {
        extensions.contains { $0.name == name }
    }

    /// The error that ended the session, if any.
    public var terminalError: SFTPError? { failure }
    public var isConnected: Bool { failure == nil }
    /// Requests awaiting a reply (for tests and diagnostics).
    public var pendingRequestCount: Int { pending.count }

    /// Graceful shutdown: close the server's input and wait (up to `timeout`) for EOF.
    public func close(timeout: Duration = .seconds(3)) async {
        guard failure == nil else { return }
        stream.closeInput()
        let stream = stream
        let watchdog = Task {
            try? await Task.sleep(for: timeout)
            stream.terminate()
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            if failure != nil { cont.resume() } else { closeWaiters.append(cont) }
        }
        watchdog.cancel()
    }

    // MARK: - plumbing

    private func startReading() {
        let incoming = stream.incoming
        // A Task created inside an actor method is isolated to the actor (SE-0420):
        // framing and delivery are plain synchronous calls, one hop per chunk.
        Task {
            var framer = PacketFramer()
            do {
                for try await chunk in incoming {
                    for packet in try framer.append(chunk) { self.deliver(packet) }
                }
                self.fail(.connectionLost(exitStatus: stream.exitInfo?.status, stderr: stream.exitInfo?.stderrTail ?? ""))
            } catch let error as SFTPError {
                self.fail(error)
                if case .badMessage = error { stream.terminate() }
            } catch {
                self.fail(.badMessage("\(error)"))
            }
        }
    }

    private func deliver(_ packet: RawPacket) {
        if packet.type == FXP.version {
            versionWaiter?.resume(returning: packet)
            versionWaiter = nil
            return
        }
        guard let id = packet.requestID else { return }
        // A reply for a cancelled request has no continuation any more: dropped here.
        pending.removeValue(forKey: id)?.resume(returning: packet)
    }

    private func fail(_ error: SFTPError) {
        if failure == nil { failure = error }
        let waiting = pending
        pending.removeAll()
        for (_, cont) in waiting { cont.resume(throwing: error) }
        versionWaiter?.resume(throwing: error)
        versionWaiter = nil
        closeWaiters.forEach { $0.resume() }
        closeWaiters.removeAll()
    }

    private func cancelRequest(_ id: UInt32) {
        pending.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    /// Patches a fresh request id into `packet`, registers the continuation and enqueues the write.
    /// Cancelling the calling task fails the request with `CancellationError`; the late reply is dropped.
    func send(_ packet: [UInt8]) async throws -> RawPacket {
        if let failure { throw failure }
        try Task.checkCancellation()
        var packet = packet
        let id = nextID
        nextID &+= 1
        if nextID == 0 { nextID = 1 }
        packet[5] = UInt8(id >> 24)
        packet[6] = UInt8(truncatingIfNeeded: id >> 16)
        packet[7] = UInt8(truncatingIfNeeded: id >> 8)
        packet[8] = UInt8(truncatingIfNeeded: id)
        return try await withTaskCancellationHandler {
            // The body runs synchronously on this actor (isolation: #isolation).
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<RawPacket, any Error>) in
                if Task.isCancelled {
                    cont.resume(throwing: CancellationError())
                    return
                }
                pending[id] = cont
                stream.send(packet)
            }
        } onCancel: {
            Task { await self.cancelRequest(id) }
        }
    }

    private func handshake() async throws {
        var initPacket = PacketWriter(rawType: FXP.initialize)
        initPacket.u32(3)
        let bytes = initPacket.finish()
        let reply = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<RawPacket, any Error>) in
            if let failure {
                cont.resume(throwing: failure)
                return
            }
            versionWaiter = cont
            stream.send(bytes)
        }
        var reader = ByteReader(reply.payload)
        serverVersion = try reader.u32()
        guard serverVersion >= 3 else { throw SFTPError.unsupported("SFTP version \(serverVersion)") }
        while reader.remaining > 0 {
            extensions.append(SFTPExtension(name: try reader.string(), data: try reader.string()))
        }
        if hasExtension("limits@openssh.com") { limits = try await fetchLimits() }
    }
}

// MARK: - reply decoding

extension SFTPClient {
    nonisolated func checkStatus(_ packet: RawPacket) throws {
        guard packet.type == FXP.status else { throw SFTPError.unexpectedPacket(packet.type) }
        var reader = ByteReader(packet.payload, at: 4)
        let code = try reader.u32()
        let message = (try? reader.string()) ?? ""
        if code != 0 { throw SFTPError.fromStatus(code, message: message) }
    }

    nonisolated func expect(_ packet: RawPacket, _ type: UInt8) throws -> ByteReader {
        if packet.type == type { return ByteReader(packet.payload, at: 4) }
        if packet.type == FXP.status { try checkStatus(packet) }
        throw SFTPError.unexpectedPacket(packet.type)
    }

    /// True when `packet` is SSH_FX_EOF; throws for any other non-OK status.
    nonisolated func isEOF(_ packet: RawPacket) throws -> Bool {
        guard packet.type == FXP.status else { return false }
        var reader = ByteReader(packet.payload, at: 4)
        if try reader.u32() == 1 { return true }
        try checkStatus(packet)
        return false
    }

    nonisolated func pathRequest(_ type: UInt8, _ path: String) -> [UInt8] {
        var writer = PacketWriter(type: type)
        writer.string(path)
        return writer.finish()
    }

    nonisolated func handleRequest(_ type: UInt8, _ handle: [UInt8]) -> [UInt8] {
        var writer = PacketWriter(type: type)
        writer.string(handle)
        return writer.finish()
    }

    nonisolated func extendedRequest(_ name: String, _ body: (inout PacketWriter) -> Void = { _ in }) -> [UInt8] {
        var writer = PacketWriter(type: FXP.extended)
        writer.string(name)
        body(&writer)
        return writer.finish()
    }

    func requireExtension(_ name: String) throws {
        guard hasExtension(name) else { throw SFTPError.unsupported(name) }
    }
}
