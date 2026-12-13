import Foundation
@testable import SFTPKit
import Testing

@Suite("TransferQueue: server → server, local → local, skipped symlinks")
struct TransferCopyTests {
    private func seedTree(_ server: FakeSFTPServer, at root: String) -> [String: [UInt8]] {
        let files: [String: [UInt8]] = [
            "a.bin": randomBytes(150_000, seed: 11), "sub/b.txt": randomBytes(12, seed: 12),
            "sub/deeper/c.bin": randomBytes(70_001, seed: 13), "empty": [],
        ]
        server.addDirectory(root)
        server.addDirectory(root + "/sub")
        server.addDirectory(root + "/sub/deeper", mode: 0o750)
        for (path, data) in files { server.addFile(root + "/" + path, data, mode: 0o640, mtime: 1_650_000_000) }
        server.addSymlink(root + "/sub/link", target: "b.txt")
        return files
    }

    @Test func sameHostCopyStreamsAPipelinedTree() async throws {
        let (server, client) = try await connectFake(.init(reverseBatch: 4))
        let files = seedTree(server, at: "/home/test/src")
        server.addDirectory("/home/test/dst")
        let queue = TransferQueue(client: client, options: .init(tuning: .init(window: 4, chunkSize: 16384)))
        let id = await queue.enqueue(TransferRequest(direction: .remoteCopy, sourcePath: "/home/test/src", destinationDirectory: "/home/test/dst"))
        let result = try #require(await queue.wait(for: id))
        #expect(result.state == .completed && result.filesDone == 4 && result.bytesDone == 220_013)
        for (path, data) in files {
            let copy = try #require(server.node("/home/test/dst/src/" + path), "\(path)")
            #expect(copy.data == data && copy.mode & 0o777 == 0o640 && copy.mtime == 1_650_000_000, "\(path)")
        }
        #expect(server.node("/home/test/dst/src/sub/deeper")?.mode == FileMode.directory | 0o750)
        #expect(result.skippedSymlinks == ["sub/link"] && result.skippedSymlinkCount == 1)
        #expect(server.node("/home/test/dst/src/sub/link") == nil)
        #expect(server.stats.largestBatch >= 4)
        #expect(server.openHandles == 0)
    }

    @Test func copyNextToItselfDuplicatesAndIntoItselfFails() async throws {
        let (server, client) = try await connectFake()
        server.addFile("/home/test/note.txt", [1, 2])
        server.addDirectory("/home/test/dir")
        let queue = TransferQueue(client: client)
        let dupRequest = TransferRequest(direction: .remoteCopy, sourcePath: "/home/test/note.txt", destinationDirectory: "/home/test")
        let dup = await queue.wait(for: queue.enqueue(dupRequest))
        #expect(dup?.state == .completed && dup?.destinationPath == "/home/test/note 2.txt")
        #expect(server.node("/home/test/note.txt")?.data == [1, 2] && server.node("/home/test/note 2.txt")?.data == [1, 2])
        let loopRequest = TransferRequest(direction: .remoteCopy, sourcePath: "/home/test/dir", destinationDirectory: "/home/test/dir")
        let loop = await queue.wait(for: queue.enqueue(loopRequest))
        #expect(loop?.state == .failed(.failure("dir cannot be copied into itself")))
    }

    @Test func crossHostCopyUsesBothClientsAndSurvivesShortReads() async throws {
        let (serverA, clientA) = try await connectFake(.init(maxReadReply: 5000))
        let (serverB, clientB) = try await connectFake(.init(reverseBatch: 3))
        let data = randomBytes(300_000, seed: 21)
        serverA.addFile("/home/test/big.bin", data, mode: 0o600, mtime: 1_600_000_123)
        let queue = TransferQueue(client: clientA)
        let id = await queue.enqueue(TransferRequest(
            source: .remote(clientA), sourcePath: "/home/test/big.bin", destination: .remote(clientB), destinationDirectory: "/home/test"
        ))
        let result = await queue.wait(for: id)
        #expect(result?.state == .completed && result?.request.direction == .remoteCopy)
        let copy = try #require(serverB.node("/home/test/big.bin"))
        #expect(copy.data == data && copy.mode & 0o777 == 0o600 && copy.mtime == 1_600_000_123)
        #expect(serverB.stats.fsyncs == 1)
        #expect(serverA.openHandles == 0 && serverB.openHandles == 0)
        #expect(serverA.node("/home/test/big.bin")?.data == data, "the source is untouched")
    }

    @Test func crossHostConflictAsksWithRemoteCopyDirection() async throws {
        let (serverA, clientA) = try await connectFake()
        let (serverB, clientB) = try await connectFake()
        serverA.addFile("/home/test/f", [1, 2, 3])
        serverB.addFile("/home/test/f", [9])
        let script = ConflictScript([ConflictDecision(.skip)])
        let queue = TransferQueue(client: nil, conflictHandler: script.handler)
        let id = await queue.enqueue(TransferRequest(
            source: .remote(clientA), sourcePath: "/home/test/f", destination: .remote(clientB), destinationDirectory: "/home/test"
        ))
        #expect(await queue.wait(for: id)?.state == .skipped)
        #expect(script.conflicts.first?.direction == .remoteCopy && script.conflicts.first?.existingSize == 1)
        #expect(serverB.node("/home/test/f")?.data == [9])
    }

    @Test func cancelServerToServerRemovesThePartialDestination() async throws {
        let (serverA, clientA) = try await connectFake(.init(stallReadsFrom: 65536))
        let (serverB, clientB) = try await connectFake()
        serverA.addFile("/home/test/huge", randomBytes(1 << 20))
        let queue = TransferQueue(client: clientA, options: .init(tuning: .init(window: 2, chunkSize: 32768)))
        let id = await queue.enqueue(TransferRequest(
            source: .remote(clientA), sourcePath: "/home/test/huge", destination: .remote(clientB), destinationDirectory: "/home/test"
        ))
        while await clientA.pendingRequestCount < 2 { try await Task.sleep(for: .milliseconds(5)) }
        await queue.cancel(id)
        #expect(await queue.wait(for: id)?.state == .cancelled)
        #expect(serverB.node("/home/test/huge") == nil)
        #expect(serverA.openHandles == 0 && serverB.openHandles == 0)
    }

    @Test func localCopyNeedsNoClientAndReportsSymlinks() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent("tree/sub"), withIntermediateDirectories: true)
        let big = randomBytes(3 << 20, seed: 31)
        try Data(big).write(to: dir.appendingPathComponent("tree/big.bin"))
        try Data([7]).write(to: dir.appendingPathComponent("tree/sub/one"))
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dir.appendingPathComponent("tree/sub/one").path)
        try fm.createSymbolicLink(atPath: dir.appendingPathComponent("tree/sub/link").path, withDestinationPath: "one")
        try fm.createDirectory(at: dir.appendingPathComponent("out"), withIntermediateDirectories: false)
        let queue = TransferQueue(client: nil)
        let id = await queue.enqueue(TransferRequest(
            source: .local, sourcePath: dir.appendingPathComponent("tree").path,
            destination: .local, destinationDirectory: dir.appendingPathComponent("out").path
        ))
        let result = try #require(await queue.wait(for: id))
        #expect(result.state == .completed && result.request.direction == .localCopy && result.bytesDone == Int64(big.count + 1))
        #expect(try [UInt8](Data(contentsOf: dir.appendingPathComponent("out/tree/big.bin"))) == big)
        let perms = try fm.attributesOfItem(atPath: dir.appendingPathComponent("out/tree/sub/one").path)[.posixPermissions]
        #expect(perms as? Int == 0o600)
        #expect(result.skippedSymlinks == ["sub/link"])
        #expect(!fm.fileExists(atPath: dir.appendingPathComponent("out/tree/sub/link").path))
    }

    @Test func remoteRequestWithoutAClientFails() async {
        let queue = TransferQueue(client: nil)
        let id = await queue.enqueue(TransferRequest(direction: .download, sourcePath: "/x", destinationDirectory: "/tmp"))
        #expect(await queue.wait(for: id)?.state == .failed(.unsupported("this transfer queue has no SFTP session")))
    }

    @Test func snapshotsAndConflictsHavePublicInitializers() {
        let request = TransferRequest(direction: .upload, sourcePath: "/a", destinationDirectory: "/b")
        let progress = TransferProgress(
            id: TransferID(), request: request, name: "a", destinationPath: "/b/a", state: .running,
            bytesDone: 5, bytesTotal: 10, skippedSymlinks: ["x"]
        )
        #expect(progress.fractionCompleted == 0.5 && progress.skippedSymlinkCount == 1)
        let conflict = TransferConflict(transferID: progress.id, direction: .upload, name: "a", destinationPath: "/b/a", existingSize: 3)
        #expect(conflict.existingSize == 3 && !conflict.sourceIsDirectory)
    }
}
