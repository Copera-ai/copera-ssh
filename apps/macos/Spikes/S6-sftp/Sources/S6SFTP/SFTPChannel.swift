import Foundation

struct SFTPExtension: Sendable {
    let name: String
    let data: String
}

/// One SFTP session. The actor owns the request-id counter and the table of pending
/// continuations; packet encoding/decoding happens in `nonisolated` methods so it runs
/// on the caller's task, and the actor is only touched for "register + enqueue" and
/// "look up + resume".
actor SFTPChannel {
    let transport: SSHTransport
    private var pending: [UInt32: CheckedContinuation<RawPacket, any Error>] = [:]
    private var nextID: UInt32 = 1
    private var failure: SFTPError?
    private var versionWaiter: CheckedContinuation<RawPacket, any Error>?
    private(set) var serverVersion: UInt32 = 0
    private(set) var extensions: [SFTPExtension] = []
    private(set) var limits: SFTPLimits?

    private init(transport: SSHTransport) { self.transport = transport }

    /// `sshArguments` must end with `-s <dest> sftp` (subsystem request).
    static func connect(sshArguments: [String]) async throws -> SFTPChannel {
        let transport = try SSHTransport(executable: "/usr/bin/ssh", arguments: sshArguments)
        let channel = SFTPChannel(transport: transport)
        await channel.startReading()
        try await channel.handshake()
        return channel
    }

    func hasExtension(_ name: String) -> Bool { extensions.contains { $0.name == name } }

    /// Graceful shutdown: close stdin and wait for the reader to see EOF.
    func close() async {
        transport.closeInput()
        if failure == nil {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in closeWaiters.append(c) }
        }
    }

    private var closeWaiters: [CheckedContinuation<Void, Never>] = []

    var lastError: SFTPError? { failure }

    // MARK: - plumbing

    private func startReading() {
        let packets = transport.packets
        transport.start()
        // Task {} created inside an actor method and capturing `self` is isolated to the actor
        // (SE-0420), so deliver/fail are plain synchronous calls: one hop per packet.
        Task {
            do {
                for try await packet in packets { self.deliver(packet) }
                self.fail(.connectionClosed(exitStatus: nil, stderr: ""))
            } catch let e as SFTPError {
                self.fail(e)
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
        guard packet.payload.count >= 4 else { return }
        let p = packet.payload
        let id = UInt32(p[0]) << 24 | UInt32(p[1]) << 16 | UInt32(p[2]) << 8 | UInt32(p[3])
        pending.removeValue(forKey: id)?.resume(returning: packet)
    }

    private func fail(_ error: SFTPError) {
        if failure == nil { failure = error }
        for (_, c) in pending { c.resume(throwing: error) }
        pending.removeAll()
        versionWaiter?.resume(throwing: error)
        versionWaiter = nil
        closeWaiters.forEach { $0.resume() }
        closeWaiters.removeAll()
    }

    /// Patch a fresh request id into the packet, register the continuation, enqueue the write.
    /// `withCheckedThrowingContinuation` takes `isolation: #isolation` in Swift 6, so the body runs
    /// synchronously on this actor and may touch `pending` without warnings.
    func send(_ packet: [UInt8]) async throws -> RawPacket {
        if let failure { throw failure }
        var packet = packet
        let id = nextID
        nextID &+= 1
        packet[5] = UInt8(id >> 24); packet[6] = UInt8(truncatingIfNeeded: id >> 16)
        packet[7] = UInt8(truncatingIfNeeded: id >> 8); packet[8] = UInt8(truncatingIfNeeded: id)
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<RawPacket, any Error>) in
            pending[id] = c
            transport.write(packet)
        }
    }

    private func handshake() async throws {
        let reply = try await withCheckedThrowingContinuation { (c: CheckedContinuation<RawPacket, any Error>) in
            versionWaiter = c
            transport.write([0, 0, 0, 5, FXP.initialize, 0, 0, 0, 3])
        }
        var r = ByteReader(reply.payload)
        serverVersion = try r.u32()
        while r.remaining > 0 { extensions.append(SFTPExtension(name: try r.string(), data: try r.string())) }
        if hasExtension("limits@openssh.com") { limits = try await fetchLimits() }
    }
}

// MARK: - reply decoding helpers

extension SFTPChannel {
    nonisolated func checkStatus(_ p: RawPacket) throws {
        guard p.type == FXP.status else { throw SFTPError.unexpectedPacket(p.type) }
        var r = ByteReader(p.payload, at: 4)
        let code = try r.u32()
        let message = (try? r.string()) ?? ""
        if code != 0 { throw SFTPError.status(code: code, message: message) }
    }

    nonisolated func expect(_ p: RawPacket, _ type: UInt8) throws -> ByteReader {
        if p.type == type { return ByteReader(p.payload, at: 4) }
        if p.type == FXP.status { try checkStatus(p) }
        throw SFTPError.unexpectedPacket(p.type)
    }

    nonisolated func pathRequest(_ type: UInt8, _ path: String) -> [UInt8] {
        var w = PacketWriter(type: type)
        w.string(path)
        return w.finish()
    }

    nonisolated func handleRequest(_ type: UInt8, _ handle: [UInt8]) -> [UInt8] {
        var w = PacketWriter(type: type)
        w.string(handle)
        return w.finish()
    }

    nonisolated func extendedRequest(_ name: String, _ body: (inout PacketWriter) -> Void = { _ in }) -> [UInt8] {
        var w = PacketWriter(type: FXP.extended)
        w.string(name)
        body(&w)
        return w.finish()
    }
}
