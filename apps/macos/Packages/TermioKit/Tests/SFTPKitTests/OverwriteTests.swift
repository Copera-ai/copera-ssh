import Foundation
@testable import SFTPKit
import Testing

@Suite("Overwriting never loses what is there before the copy is complete")
struct OverwriteTests {
    private static let overwriteAll = ConflictDecision(.overwrite, applyToAll: true)

    private func run(
        _ request: TransferRequest, _ answers: [ConflictDecision] = [overwriteAll], options: TransferQueueOptions = .init()
    ) async -> (TransferProgress?, [TransferConflict]) {
        let script = ConflictScript(answers)
        let queue = TransferQueue(client: nil, options: options, conflictHandler: script.handler)
        let result = await queue.wait(for: queue.enqueue(request))
        return (result, script.conflicts)
    }

    private func expectFailure(_ result: TransferProgress?, _ text: String) {
        guard case let .failed(error) = result?.state else {
            Issue.record("expected a failure, got \(String(describing: result?.state))")
            return
        }
        #expect(error.description.contains(text), "\(error)")
    }

    // MARK: The same file on both sides

    /// Writing over the file itself would empty it: these servers cannot rename over a file.
    private static let direct = FakeSFTPServer.Config(extensions: [])

    @Test func aFileReplacedByItselfStaysAsItIs() async throws {
        let (server, client) = try await connectFake()
        let again = try await connectAgain(to: server)
        server.addFile("/home/test/f", [1, 2, 3])
        let (result, _) = await run(TransferRequest(
            source: .remote(client), sourcePath: "/home/test/f", destination: .remote(again), destinationDirectory: "/home/test"
        ))
        #expect(result?.state == .completed)
        #expect(server.node("/home/test/f")?.data == [1, 2, 3] && server.node("/home/test/f")?.mtime == 1_700_000_000)
        #expect(server.paths(in: "/home/test") == ["/home/test/f"])
    }

    @Test func theSameFileThroughTwoConnectionsIsRefused() async throws {
        let (server, client) = try await connectFake(Self.direct)
        let again = try await connectAgain(to: server)
        server.addFile("/home/test/f", [1, 2, 3])
        let (result, _) = await run(TransferRequest(
            source: .remote(client), sourcePath: "/home/test/f", destination: .remote(again), destinationDirectory: "/home/test"
        ))
        expectFailure(result, "same file")
        #expect(server.node("/home/test/f")?.data == [1, 2, 3])
        #expect(server.node("/home/test/f")?.mtime == 1_700_000_000)
        #expect(server.paths(in: "/home/test") == ["/home/test/f"])
    }

    @Test func theSameFileThroughALinkedFolderIsRefused() async throws {
        let (server, client) = try await connectFake(Self.direct)
        server.addDirectory("/home/test/real")
        server.addFile("/home/test/real/f", [1, 2, 3])
        server.addSymlink("/home/test/alias", target: "real")
        let (result, _) = await run(TransferRequest(
            source: .remote(client), sourcePath: "/home/test/alias/f", destination: .remote(client), destinationDirectory: "/home/test/real"
        ))
        expectFailure(result, "same file")
        #expect(server.node("/home/test/real/f")?.data == [1, 2, 3])
    }

    @Test func theSameFolderThroughTwoConnectionsIsRefusedBeforeAnythingIsWritten() async throws {
        let (server, client) = try await connectFake(Self.direct)
        let again = try await connectAgain(to: server)
        server.addDirectory("/home/test/d")
        server.addFile("/home/test/d/a", [1])
        server.addFile("/home/test/d/b", [2])
        let (result, _) = await run(TransferRequest(
            source: .remote(client), sourcePath: "/home/test/d", destination: .remote(again), destinationDirectory: "/home/test"
        ))
        expectFailure(result, "same file")
        #expect(server.node("/home/test/d/a")?.data == [1] && server.node("/home/test/d/b")?.data == [2])
    }

    @Test func theSameLocalFileThroughALinkedFolderIsRefused() async throws {
        let dir = try makeTempDirectory()
        let real = dir.appendingPathComponent("real")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
        try Data([1, 2, 3]).write(to: real.appendingPathComponent("f"))
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("alias"), withDestinationURL: real)
        let (result, _) = await run(TransferRequest(
            source: .local, sourcePath: dir.appendingPathComponent("alias/f").path, destination: .local, destinationDirectory: real.path
        ))
        expectFailure(result, "same file")
        #expect(try Data(contentsOf: real.appendingPathComponent("f")) == Data([1, 2, 3]))
    }

    @Test func filesThatOnlyLookAlikeAreCopied() async throws {
        let (serverA, clientA) = try await connectFake()
        let (serverB, clientB) = try await connectFake(Self.direct)
        serverA.addFile("/home/test/f", [1, 2, 3])
        serverB.addFile("/home/test/f", [7, 8, 9])
        let (result, _) = await run(TransferRequest(
            source: .remote(clientA), sourcePath: "/home/test/f", destination: .remote(clientB), destinationDirectory: "/home/test"
        ))
        #expect(result?.state == .completed)
        #expect(serverB.node("/home/test/f")?.data == [1, 2, 3])
        #expect(serverB.paths(in: "/home/test") == ["/home/test/f"])
    }

    // MARK: Another kind of item

    @Test func anAnswerAboutFilesNeverReplacesAFolder() async throws {
        let (server, client) = try await connectFake()
        let dir = try makeTempDirectory()
        for name in ["x", "y"] { try Data([1]).write(to: dir.appendingPathComponent(name)) }
        server.addFile("/home/test/x", [0])
        server.addDirectory("/home/test/y")
        server.addFile("/home/test/y/precious", [5])
        let script = ConflictScript([Self.overwriteAll, ConflictDecision(.skip)])
        let queue = TransferQueue(client: client, options: .init(maxConcurrent: 1), conflictHandler: script.handler)
        for name in ["x", "y"] {
            await queue.enqueue(TransferRequest(
                direction: .upload, sourcePath: dir.appendingPathComponent(name).path, destinationDirectory: "/home/test"
            ))
        }
        await queue.waitUntilIdle()
        #expect(script.conflicts.map(\.name) == ["x", "y"])
        #expect(server.node("/home/test/x")?.data == [1])
        #expect(server.node("/home/test/y/precious")?.data == [5])
    }

    @Test func aReplacedFolderStaysUntilTheCopyIsComplete() async throws {
        let (serverA, clientA) = try await connectFake(.init(failPaths: ["/home/test/broken": 3]))
        let (serverB, clientB) = try await connectFake()
        serverA.addDirectory("/home/test/up")
        serverA.addFile("/home/test/up/item", [1, 2], mode: 0o644)
        serverB.addDirectory("/home/test/item")
        serverB.addFile("/home/test/item/precious", [5])
        let request = TransferRequest(
            source: .remote(clientA), sourcePath: "/home/test/up/item", destination: .remote(clientB), destinationDirectory: "/home/test"
        )
        // The source ends early, so the copy fails.
        let (cut, _) = await run(
            TransferRequest(
                source: .remote(try await connectCut(serverA)), sourcePath: "/home/test/up/item",
                destination: .remote(clientB), destinationDirectory: "/home/test"
            ), [ConflictDecision(.overwrite)]
        )
        expectFailure(cut, "2 of the 9 bytes")
        #expect(serverB.paths(in: "/home/test") == ["/home/test/item", "/home/test/item/precious"])

        let (result, _) = await run(request, [ConflictDecision(.overwrite)])
        #expect(result?.state == .completed)
        #expect(serverB.node("/home/test/item")?.data == [1, 2])
        #expect(serverB.paths(in: "/home/test") == ["/home/test/item"])
    }

    private func connectCut(_ server: FakeSFTPServer) async throws -> SFTPClient {
        var config = server.config
        config.claimedSizes = ["/home/test/up/item": 9]
        return try await SFTPClient.connect(stream: FakeSFTPServer(config: config, machine: server).clientStream)
    }

    // MARK: Stopping

    @Test func aStoppedDownloadKeepsTheOldFile() async throws {
        let (server, client) = try await connectFake(.init(stallReadsFrom: 65536))
        server.addFile("/home/test/huge", randomBytes(1 << 20))
        let dir = try makeTempDirectory()
        let old = dir.appendingPathComponent("huge")
        try Data([4, 5]).write(to: old)
        try await stopWhileStalled(client, TransferRequest(direction: .download, sourcePath: "/home/test/huge", destinationDirectory: dir.path))
        #expect(try Data(contentsOf: old) == Data([4, 5]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["huge"])
    }

    @Test func aStoppedUploadKeepsTheOldFile() async throws {
        let (server, client) = try await connectFake(.init(stallWritesFrom: 65536))
        server.addFile("/home/test/huge", [4, 5])
        let dir = try makeTempDirectory()
        try Data(randomBytes(1 << 20)).write(to: dir.appendingPathComponent("huge"))
        try await stopWhileStalled(client, TransferRequest(
            direction: .upload, sourcePath: dir.appendingPathComponent("huge").path, destinationDirectory: "/home/test"
        ))
        #expect(server.node("/home/test/huge")?.data == [4, 5])
        #expect(server.paths(in: "/home/test") == ["/home/test/huge"])
    }

    private func stopWhileStalled(_ client: SFTPClient, _ request: TransferRequest) async throws {
        let queue = TransferQueue(
            client: client, options: .init(conflictPolicy: .always(.overwrite), tuning: .init(window: 2, chunkSize: 32768))
        )
        let id = await queue.enqueue(request)
        while await client.pendingRequestCount < 2 { try await Task.sleep(for: .milliseconds(5)) }
        await queue.cancel(id)
        #expect(await queue.wait(for: id)?.state == .cancelled)
    }

    @Test func aFileThatCannotBeOpenedForWritingStays() async throws {
        let (server, client) = try await connectFake()
        server.addFile("/home/test/f", [9], mode: 0o444)
        let dir = try makeTempDirectory()
        try Data([1]).write(to: dir.appendingPathComponent("f"))
        let (result, _) = await run(TransferRequest(
            source: .local, sourcePath: dir.appendingPathComponent("f").path, destination: .remote(client), destinationDirectory: "/home/test"
        ))
        expectFailure(result, "Permission denied")
        #expect(server.node("/home/test/f")?.data == [9])
        #expect(server.paths(in: "/home/test") == ["/home/test/f"])
    }

    // MARK: What the question says

    @Test func theQuestionTellsWhatOverwritingWouldDo() async throws {
        let upload = { (server: FakeSFTPServer, client: SFTPClient) -> TransferConflict? in
            let dir = try makeTempDirectory()
            try Data([1]).write(to: dir.appendingPathComponent("f"))
            let request = TransferRequest(
                source: .local, sourcePath: dir.appendingPathComponent("f").path,
                destination: .remote(client), destinationDirectory: "/home/test"
            )
            let (result, conflicts) = await self.run(request, [ConflictDecision(.overwrite)])
            #expect(result?.state == .completed)
            #expect(server.node("/home/test/f")?.data == [1])
            #expect(server.paths(in: "/home/test") == ["/home/test/f"], "nothing hidden stays behind")
            return conflicts.first
        }
        var (server, client) = try await connectFake()
        server.addFile("/home/test/f", [9])
        var conflict = try await upload(server, client)
        #expect(conflict?.replacesOtherKind == false && conflict?.stoppingLosesExisting == false)

        (server, client) = try await connectFake()
        server.addDirectory("/home/test/f")
        conflict = try await upload(server, client)
        #expect(conflict?.replacesOtherKind == true && conflict?.stoppingLosesExisting == false)

        // A new file would belong to someone else.
        (server, client) = try await connectFake()
        server.addFile("/home/test/f", [9], uid: 0)
        conflict = try await upload(server, client)
        #expect(conflict?.stoppingLosesExisting == true)
        #expect(server.node("/home/test/f")?.uid == 0)

        // Windows: a new file would get the rights of its folder.
        (server, client) = try await connectFake(.init(pathPrefix: "/C:"))
        server.addFile("/home/test/f", [9])
        #expect(try await upload(server, client)?.stoppingLosesExisting == true)

        // No way to rename over a file.
        (server, client) = try await connectFake(.init(extensions: []))
        server.addFile("/home/test/f", [9])
        #expect(try await upload(server, client)?.stoppingLosesExisting == true)
    }

    @Test func aPolicyWithoutQuestionsNeverReplacesAFolder() async throws {
        let (server, client) = try await connectFake()
        server.addDirectory("/home/test/f")
        let dir = try makeTempDirectory()
        try Data([1]).write(to: dir.appendingPathComponent("f"))
        let queue = TransferQueue(client: client, options: .init(conflictPolicy: .always(.overwrite)))
        let result = await queue.wait(for: queue.enqueue(TransferRequest(
            direction: .upload, sourcePath: dir.appendingPathComponent("f").path, destinationDirectory: "/home/test"
        )))
        #expect(result?.state == .failed(.destinationExists("/home/test/f")))
        #expect(server.node("/home/test/f")?.kind == .directory)
    }

    @Test func filesThatCannotBeToldApartAreRefused() async throws {
        let (serverA, clientA) = try await connectFake()
        let (serverB, clientB) = try await connectFake(.init(extensions: [], refusesTimes: true))
        serverA.addFile("/home/test/f", [1, 2, 3])
        serverB.addFile("/home/test/f", [7, 8, 9])
        let (result, _) = await run(TransferRequest(
            source: .remote(clientA), sourcePath: "/home/test/f", destination: .remote(clientB), destinationDirectory: "/home/test"
        ))
        expectFailure(result, "same file")
        #expect(serverB.node("/home/test/f")?.data == [7, 8, 9])
    }

    @Test func aReplacedLocalFileKeepsItsTagsAndAFolderMakesWay() async throws {
        let (from, to) = (try makeTempDirectory(), try makeTempDirectory())
        for name in ["f", "g"] { try Data([1]).write(to: from.appendingPathComponent(name)) }
        let old = to.appendingPathComponent("f").path
        try Data([9]).write(to: to.appendingPathComponent("f"))
        #expect(setxattr(old, "example.tag", "x", 1, 0, 0) == 0)
        try FileManager.default.createDirectory(at: to.appendingPathComponent("g/sub"), withIntermediateDirectories: true)
        for name in ["f", "g"] {
            let (result, _) = await run(TransferRequest(
                source: .local, sourcePath: from.appendingPathComponent(name).path, destination: .local, destinationDirectory: to.path
            ), [ConflictDecision(.overwrite)])
            #expect(result?.state == .completed)
            #expect(try Data(contentsOf: to.appendingPathComponent(name)) == Data([1]))
        }
        #expect(getxattr(old, "example.tag", nil, 0, 0, 0) == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: to.path).sorted() == ["f", "g"])
    }

    // MARK: Links

    @Test func aFileReplacesALinkInAMergedFolderInsteadOfWritingThroughIt() async throws {
        let (server, client) = try await connectFake()
        server.addDirectory("/home/test/d")
        server.addFile("/home/test/elsewhere", [7])
        server.addSymlink("/home/test/d/f", target: "/home/test/elsewhere")
        let dir = try makeTempDirectory()
        let source = dir.appendingPathComponent("d")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        try Data([1]).write(to: source.appendingPathComponent("f"))
        let (result, _) = await run(TransferRequest(
            source: .local, sourcePath: source.path, destination: .remote(client), destinationDirectory: "/home/test"
        ))
        #expect(result?.state == .completed)
        #expect(server.node("/home/test/elsewhere")?.data == [7])
        #expect(server.node("/home/test/d/f")?.kind == .file && server.node("/home/test/d/f")?.data == [1])
        #expect(server.paths(in: "/home/test") == ["/home/test/d", "/home/test/d/f", "/home/test/elsewhere"])
    }
}

@Suite("A transfer tells what it did not copy")
struct IncompleteTransferTests {
    @Test func aDownloadCutShortFails() async throws {
        let (server, client) = try await connectFake(.init(claimedSizes: ["/home/test/f": 200_000]))
        server.addFile("/home/test/f", randomBytes(120_000))
        let dir = try makeTempDirectory()
        let queue = TransferQueue(client: client)
        let result = await queue.wait(for: queue.enqueue(TransferRequest(
            direction: .download, sourcePath: "/home/test/f", destinationDirectory: dir.path
        )))
        #expect(result?.state == .failed(.failure("The server sent only 120000 of the 200000 bytes of f")))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test func filesInSysMaySayMoreThanTheyHold() async throws {
        let (server, client) = try await connectFake(.init(claimedSizes: ["/sys/class/mtu": 4096]))
        server.addDirectory("/sys")
        server.addDirectory("/sys/class")
        server.addFile("/sys/class/mtu", [1, 2])
        let dir = try makeTempDirectory()
        let queue = TransferQueue(client: client)
        let result = await queue.wait(for: queue.enqueue(TransferRequest(
            direction: .download, sourcePath: "/sys/class/mtu", destinationDirectory: dir.path
        )))
        #expect(result?.state == .completed)
        #expect(try Data(contentsOf: dir.appendingPathComponent("mtu")) == Data([1, 2]))
    }

    @Test func aFileOfUnknownLengthIsReadToItsEnd() async throws {
        // System files often claim to be empty.
        let (server, client) = try await connectFake(.init(claimedSizes: ["/home/test/cpuinfo": 0]))
        let data = randomBytes(90_000)
        server.addFile("/home/test/cpuinfo", data)
        let dir = try makeTempDirectory()
        let queue = TransferQueue(client: client)
        let result = await queue.wait(for: queue.enqueue(TransferRequest(
            direction: .download, sourcePath: "/home/test/cpuinfo", destinationDirectory: dir.path
        )))
        #expect(result?.state == .completed)
        #expect(try [UInt8](Data(contentsOf: dir.appendingPathComponent("cpuinfo"))) == data)
    }

    @Test func filesListedWithoutATypeAreCopied() async throws {
        let (server, client) = try await connectFake(.init(listsWithoutTypes: true))
        server.addDirectory("/home/test/d")
        server.addDirectory("/home/test/d/sub")
        server.addFile("/home/test/d/a", [1])
        server.addFile("/home/test/d/sub/b", [2])
        let dir = try makeTempDirectory()
        let queue = TransferQueue(client: client)
        let result = await queue.wait(for: queue.enqueue(TransferRequest(
            direction: .download, sourcePath: "/home/test/d", destinationDirectory: dir.path
        )))
        #expect(result?.state == .completed && result?.filesDone == 2)
        #expect(try Data(contentsOf: dir.appendingPathComponent("d/sub/b")) == Data([2]))
        #expect(try await RemoteFileSystem(client: client).list("/home/test/d").map(\.kind) == [.file, .directory])
    }

    @Test func whatIsNeitherAFileNorAFolderIsReported() async throws {
        let (server, client) = try await connectFake(.init(typelessPaths: ["/home/test/d/unknown"]))
        server.addDirectory("/home/test/d")
        server.addFile("/home/test/d/a", [1])
        server.addFile("/home/test/d/unknown", [2])
        server.addPipe("/home/test/d/pipe")
        let dir = try makeTempDirectory()
        let queue = TransferQueue(client: client)
        let folder = await queue.wait(for: queue.enqueue(TransferRequest(
            direction: .download, sourcePath: "/home/test/d", destinationDirectory: dir.path
        )))
        #expect(folder?.state == .completed && folder?.skippedOthers == ["pipe", "unknown"])
        let pipe = await queue.wait(for: queue.enqueue(TransferRequest(
            direction: .download, sourcePath: "/home/test/d/pipe", destinationDirectory: dir.path
        )))
        #expect(pipe?.state == .failed(.failure("pipe is not a file or a folder")))
    }

    @Test func aNameThatLeadsOutOfTheFolderIsIgnored() async throws {
        let (server, client) = try await connectFake(.init(extraNames: ["../outside"]))
        server.addDirectory("/home/test/d")
        server.addFile("/home/test/outside", [6])
        let dir = try makeTempDirectory()
        let queue = TransferQueue(client: client)
        _ = await queue.wait(for: queue.enqueue(TransferRequest(
            direction: .download, sourcePath: "/home/test/d", destinationDirectory: dir.path
        )))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["d"])
        #expect(try await RemoteFileSystem(client: client).list("/home/test/d").isEmpty)
    }
}
