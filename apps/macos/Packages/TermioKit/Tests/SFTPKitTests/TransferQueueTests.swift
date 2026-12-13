import Foundation
@testable import SFTPKit
import Synchronization
import Testing

/// Records conflicts and answers from a script.
final class ConflictScript: Sendable {
    private let answers: Mutex<[ConflictDecision]>
    private let seen = Mutex<[TransferConflict]>([])

    init(_ answers: [ConflictDecision]) {
        self.answers = Mutex(answers)
    }

    var conflicts: [TransferConflict] { seen.withLock { $0 } }

    var handler: ConflictHandler {
        { conflict in
            self.seen.withLock { $0.append(conflict) }
            return self.answers.withLock { $0.isEmpty ? ConflictDecision(.skip) : $0.removeFirst() }
        }
    }
}

@Suite("TransferQueue against the fake server")
struct TransferQueueTests {
    private func writeTree(_ root: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("tree/sub/deeper"), withIntermediateDirectories: true)
        try Data(randomBytes(70000, seed: 1)).write(to: root.appendingPathComponent("tree/a.bin"))
        try Data(randomBytes(10, seed: 2)).write(to: root.appendingPathComponent("tree/sub/b.txt"))
        try Data(randomBytes(0, seed: 3)).write(to: root.appendingPathComponent("tree/sub/deeper/empty"))
        try Data([9]).write(to: root.appendingPathComponent("tree/.dot"))
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: root.appendingPathComponent("tree/sub/b.txt").path)
    }

    @Test func fileUploadPreservesTimesAndPermissionsAndStreamsProgress() async throws {
        // limits: 64 KiB writes. Replies past the first chunk wait until the test has seen a
        // running snapshot, so the intermediate progress is observed deterministically.
        let (server, client) = try await connectFake(.init(gateWritesFrom: 65536))
        let dir = try makeTempDirectory()
        let local = dir.appendingPathComponent("doc.bin")
        let data = randomBytes(150_000)
        try Data(data).write(to: local)
        let mtime = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: mtime, .posixPermissions: 0o640], ofItemAtPath: local.path)

        let queue = TransferQueue(client: client, options: .init(progressInterval: .zero))
        let updates = await queue.updates()
        let id = await queue.enqueue(TransferRequest(direction: .upload, sourcePath: local.path, destinationDirectory: "/home/test"))
        var snapshots: [TransferProgress] = []
        for await snapshot in updates where snapshot.id == id {
            snapshots.append(snapshot)
            if snapshot.state == .running, snapshot.bytesDone > 0 { server.openGate() }
            if snapshot.state.isFinished { break }
        }
        let final = try #require(snapshots.last)
        #expect(final.state == .completed)
        #expect(final.bytesDone == 150_000 && final.bytesTotal == 150_000 && final.filesDone == 1)
        #expect(final.fractionCompleted == 1)
        #expect(snapshots.contains { $0.state == .running && $0.bytesDone == 65536 })
        let node = try #require(server.node("/home/test/doc.bin"))
        #expect(node.data == data)
        #expect(node.mtime == 1_600_000_000)
        #expect(node.mode & 0o777 == 0o640)
    }

    @Test func directoryRoundTripIsRecursive() async throws {
        let (server, client) = try await connectFake()
        let dir = try makeTempDirectory()
        try writeTree(dir)
        let queue = TransferQueue(client: client)
        let up = await queue.enqueue(TransferRequest(
            direction: .upload, sourcePath: dir.appendingPathComponent("tree").path, destinationDirectory: "/home/test"
        ))
        let uploaded = try #require(await queue.wait(for: up))
        #expect(uploaded.state == .completed)
        #expect(uploaded.filesTotal == 4 && uploaded.filesDone == 4 && uploaded.bytesTotal == 70011)
        #expect(server.node("/home/test/tree/sub/deeper")?.kind == .directory)
        #expect(server.node("/home/test/tree/sub/b.txt")?.mode == FileMode.regular | 0o600)

        let back = dir.appendingPathComponent("back")
        try FileManager.default.createDirectory(at: back, withIntermediateDirectories: false)
        let down = await queue.enqueue(TransferRequest(direction: .download, sourcePath: "/home/test/tree", destinationDirectory: back.path))
        #expect(await queue.wait(for: down)?.state == .completed)
        for file in ["a.bin", "sub/b.txt", "sub/deeper/empty", ".dot"] {
            let original = try Data(contentsOf: dir.appendingPathComponent("tree/\(file)"))
            #expect(try Data(contentsOf: back.appendingPathComponent("tree/\(file)")) == original, "\(file)")
        }
        let perms = try FileManager.default.attributesOfItem(atPath: back.appendingPathComponent("tree/sub/b.txt").path)[.posixPermissions]
        #expect(perms as? Int == 0o600)
    }

    @Test func conflictAnswersSkipKeepBothOverwrite() async throws {
        let (server, client) = try await connectFake()
        let dir = try makeTempDirectory()
        let local = dir.appendingPathComponent("same.txt")
        try Data([1, 2, 3]).write(to: local)
        server.addFile("/home/test/same.txt", [9])
        let script = ConflictScript([ConflictDecision(.skip), ConflictDecision(.keepBoth), ConflictDecision(.overwrite)])
        let queue = TransferQueue(client: client, conflictHandler: script.handler)
        let request = TransferRequest(direction: .upload, sourcePath: local.path, destinationDirectory: "/home/test")

        #expect(await queue.wait(for: queue.enqueue(request))?.state == .skipped)
        #expect(server.node("/home/test/same.txt")?.data == [9])

        let kept = await queue.wait(for: queue.enqueue(request))
        #expect(kept?.state == .completed && kept?.destinationPath == "/home/test/same 2.txt")
        #expect(server.node("/home/test/same 2.txt")?.data == [1, 2, 3])

        #expect(await queue.wait(for: queue.enqueue(request))?.state == .completed)
        #expect(server.node("/home/test/same.txt")?.data == [1, 2, 3])

        let first = try #require(script.conflicts.first)
        #expect(first.name == "same.txt" && first.existingSize == 1 && first.sourceSize == 3 && first.direction == .upload)
    }

    @Test func applyToAllAsksOnce() async throws {
        let (server, client) = try await connectFake()
        let dir = try makeTempDirectory()
        for name in ["x", "y"] {
            try Data([1]).write(to: dir.appendingPathComponent(name))
            server.addFile("/home/test/\(name)", [0])
        }
        let script = ConflictScript([ConflictDecision(.overwrite, applyToAll: true)])
        let queue = TransferQueue(client: client, options: .init(maxConcurrent: 1), conflictHandler: script.handler)
        for name in ["x", "y"] {
            await queue.enqueue(TransferRequest(direction: .upload, sourcePath: dir.appendingPathComponent(name).path, destinationDirectory: "/home/test"))
        }
        await queue.waitUntilIdle()
        #expect(script.conflicts.count == 1)
        #expect(await queue.transfers.allSatisfy { $0.state == .completed })
        #expect(server.node("/home/test/y")?.data == [1])
    }

    @Test func conflictWithoutHandlerFails() async throws {
        let (server, client) = try await connectFake()
        server.addFile("/home/test/f", [0])
        let dir = try makeTempDirectory()
        try Data([1]).write(to: dir.appendingPathComponent("f"))
        let queue = TransferQueue(client: client)
        let id = await queue.enqueue(TransferRequest(direction: .upload, sourcePath: dir.appendingPathComponent("f").path, destinationDirectory: "/home/test"))
        #expect(await queue.wait(for: id)?.state == .failed(.destinationExists("/home/test/f")))
    }

    @Test(arguments: [PartialFilePolicy.remove, .keep])
    func cancelMidDownloadHonoursPartialPolicy(policy: PartialFilePolicy) async throws {
        let (server, client) = try await connectFake(.init(stallReadsFrom: 65536))
        server.addFile("/home/test/huge", randomBytes(1 << 20))
        let dir = try makeTempDirectory()
        let queue = TransferQueue(client: client, options: .init(partialFilePolicy: policy, tuning: .init(window: 2, chunkSize: 32768)))
        let id = await queue.enqueue(TransferRequest(direction: .download, sourcePath: "/home/test/huge", destinationDirectory: dir.path))
        while await client.pendingRequestCount < 2 { try await Task.sleep(for: .milliseconds(5)) }
        await queue.cancel(id)
        #expect(await queue.wait(for: id)?.state == .cancelled)
        let exists = FileManager.default.fileExists(atPath: dir.appendingPathComponent("huge").path)
        #expect(exists == (policy == .keep))
        #expect(server.openHandles == 0)
    }

    @Test func concurrencyLimitKeepsLaterJobsQueued() async throws {
        let (server, client) = try await connectFake(.init(stallReadsFrom: 0))
        server.addFile("/home/test/one", randomBytes(10))
        server.addFile("/home/test/two", randomBytes(10))
        let dir = try makeTempDirectory()
        let queue = TransferQueue(client: client, options: .init(maxConcurrent: 1))
        let first = await queue.enqueue(TransferRequest(direction: .download, sourcePath: "/home/test/one", destinationDirectory: dir.path))
        let second = await queue.enqueue(TransferRequest(direction: .download, sourcePath: "/home/test/two", destinationDirectory: dir.path))
        while await client.pendingRequestCount < 1 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await queue.progress(for: first)?.state == .running)
        #expect(await queue.progress(for: second)?.state == .queued)
        await queue.cancelAll()
        await queue.waitUntilIdle()
        #expect(await queue.transfers.allSatisfy { $0.state == .cancelled })
        await queue.removeFinished()
        #expect(await queue.transfers.isEmpty)
    }
}
