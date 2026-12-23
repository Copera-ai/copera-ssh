import Foundation
@testable import SFTPKit
import Testing

extension SFTPClient {
    /// As if the server could not rename over a file.
    func writeDirectly() { replacesByRename = false }
}

@Suite("Transfers that write to one path")
struct SameDestinationTests {
    private func file(_ byte: UInt8, count: Int, named name: String = "f") throws -> String {
        let file = try makeTempDirectory().appendingPathComponent(name)
        try Data(repeating: byte, count: count).write(to: file)
        return file.path
    }

    private func upload(_ path: String, to client: SFTPClient) -> TransferRequest {
        TransferRequest(source: .local, sourcePath: path, destination: .remote(client), destinationDirectory: "/home/test")
    }

    @Test func theSecondOfTwoRunningTransfersTakesAnotherName() async throws {
        let (server, client) = try await connectFake(.init(gateWritesFrom: 0))
        let queue = TransferQueue(client: nil)
        let first = await queue.enqueue(try upload(file(1, count: 100), to: client))
        while await client.pendingRequestCount == 0 { try await Task.sleep(for: .milliseconds(2)) }
        // Of another pane: its queue knows nothing of the first.
        let other = TransferQueue(client: nil)
        let second = await other.enqueue(try upload(file(2, count: 100), to: client))
        for _ in 0..<1000 where await other.progress(for: second)?.destinationPath != "/home/test/f 2" {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await other.progress(for: second)?.destinationPath == "/home/test/f 2")
        server.openGate()
        #expect(await queue.wait(for: first)?.state == .completed)
        #expect(await other.wait(for: second)?.state == .completed)
        #expect(server.node("/home/test/f")?.data == [UInt8](repeating: 1, count: 100))
        #expect(server.node("/home/test/f 2")?.data == [UInt8](repeating: 2, count: 100))
    }

    @Test func aPathIsFreeAgainWhenTheTransferIsOver() async throws {
        let (server, client) = try await connectFake()
        let queue = TransferQueue(client: nil, options: .init(conflictPolicy: .always(.overwrite)))
        for byte in [UInt8(1), 2] {
            let result = await queue.wait(for: queue.enqueue(try upload(file(byte, count: 10), to: client)))
            #expect(result?.state == .completed && result?.destinationPath == "/home/test/f")
        }
        #expect(server.paths(in: "/home/test") == ["/home/test/f"])
    }

    @Test func twoConnectionsNeverWriteToOneFileAtATime() async throws {
        let config = FakeSFTPServer.Config(extensions: [], gateWritesFrom: 0)
        let (server, one) = try await connectFake(config)
        let again = FakeSFTPServer(config: .init(extensions: []), machine: server)
        let two = try await SFTPClient.connect(stream: again.clientStream)
        server.addFile("/home/test/f", [9])
        let queue = TransferQueue(client: nil, options: .init(conflictPolicy: .always(.overwrite)))
        let first = await queue.enqueue(try upload(file(1, count: 5000), to: one))
        while server.node("/home/test/f")?.data.contains(1) != true { try await Task.sleep(for: .milliseconds(2)) }
        let second = await queue.enqueue(try upload(file(2, count: 300), to: two))
        try await Task.sleep(for: .milliseconds(80))
        #expect(await queue.progress(for: second)?.bytesDone == 0)
        #expect(server.node("/home/test/f")?.data.contains(2) == false)
        server.openGate()
        #expect(await queue.wait(for: first)?.state == .completed)
        #expect(await queue.wait(for: second)?.state == .completed)
        #expect(server.node("/home/test/f")?.data == [UInt8](repeating: 2, count: 300))
    }

    @Test func aFileThatAppearedMeanwhileIsNotOverwritten() async throws {
        let (server, client) = try await connectFake()
        server.addFile("/home/test/f", [1])
        let path = try file(2, count: 10)
        await #expect(throws: SFTPError.destinationExists("/home/test/f")) {
            try await client.upload(path, to: "/home/test/f", isNew: true)
        }
        await #expect(throws: SFTPError.destinationExists("/home/test/f")) {
            try await SFTPClient.copy(
                RemoteFile(client: client, path: "/home/test/f"), to: RemoteFile(client: client, path: "/home/test/f"), isNew: true
            )
        }
        await #expect(throws: SFTPError.destinationExists(path)) { try await client.download("/home/test/f", to: path, isNew: true) }
        #expect(server.node("/home/test/f")?.data == [1])
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)).count == 10)
        #expect(server.openHandles == 0)
    }

    @Test func aTransferToOneServerDoesNotWaitForAnother() async throws {
        let (slow, one) = try await connectFake(.init(gateWritesFrom: 0))
        let (fast, two) = try await connectFake()
        let queue = TransferQueue(client: nil)
        let first = await queue.enqueue(try upload(file(1, count: 10), to: one))
        while slow.node("/home/test/f") == nil { try await Task.sleep(for: .milliseconds(2)) }
        let second = await queue.wait(for: queue.enqueue(try upload(file(2, count: 10), to: two)))
        #expect(second?.state == .completed && fast.node("/home/test/f")?.data.count == 10)
        slow.openGate()
        #expect(await queue.wait(for: first)?.state == .completed)
    }

    @Test func anAnswerForAllReachesTheTransfersThatWait() async throws {
        let (server, client) = try await connectFake()
        let paths = try ["x", "y", "z"].map { try file(1, count: 1, named: $0) }
        for name in ["x", "y", "z"] { server.addFile("/home/test/\(name)", [0]) }
        let script = ConflictScript([ConflictDecision(.overwrite, applyToAll: true)])
        let queue = TransferQueue(client: nil, options: .init(maxConcurrent: 3), conflictHandler: { conflict in
            try? await Task.sleep(for: .milliseconds(50))
            return await script.handler(conflict)
        })
        for path in paths { await queue.enqueue(upload(path, to: client)) }
        await queue.waitUntilIdle()
        #expect(script.conflicts.count == 1)
        #expect(await queue.transfers.allSatisfy { $0.state == .completed })
    }

    @Test func aWaitForALockCanBeCancelled() async throws {
        let (lock, name) = (NamedLock(), "n")
        try await lock.acquire(name)
        let cancelled = Task { try await lock.acquire(name) }
        let next = Task { try await lock.acquire(name) }
        try await Task.sleep(for: .milliseconds(30))
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        lock.release(name)
        try await next.value
        lock.release(name)
        try await lock.acquire(name)
    }
}
