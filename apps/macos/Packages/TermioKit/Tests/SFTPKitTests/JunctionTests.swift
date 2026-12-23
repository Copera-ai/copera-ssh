import Foundation
@testable import SFTPKit
import Testing

/// OpenSSH for Windows lists a junction as a folder. What it leads to is never copied, written to or
/// deleted.
@Suite struct JunctionTests {
    private static let windows = FakeSFTPServer.Config(pathPrefix: "/C:")

    private func connect(_ config: FakeSFTPServer.Config = windows) async throws -> (FakeSFTPServer, SFTPClient) {
        let (server, client) = try await connectFake(config)
        server.addDirectory("/home/test/outside")
        server.addFile("/home/test/outside/precious", [7])
        server.addDirectory("/home/test/work")
        server.addDirectory("/home/test/work/sub")
        server.addFile("/home/test/work/sub/f", [1])
        server.addJunction("/home/test/work/link", target: "/home/test/outside")
        return (server, client)
    }

    private func folder(_ files: [String]) throws -> String {
        let root = try makeTempDirectory().appendingPathComponent("work")
        for file in files {
            let url = root.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: url)
        }
        return root.path
    }

    private func run(_ request: TransferRequest) async -> TransferProgress? {
        let queue = TransferQueue(client: nil, options: .init(conflictPolicy: .always(.overwrite)))
        return await queue.wait(for: queue.enqueue(request))
    }

    @Test func aJunctionIsListedAsALink() async throws {
        let (_, client) = try await connect()
        let entries = try await RemoteFileSystem(client: client).list("/home/test/work")
        #expect(entries.first { $0.name == "link" }?.kind == .symlink)
        #expect(entries.first { $0.name == "link" }?.isNavigable == true)
        #expect(entries.first { $0.name == "sub" }?.kind == .directory)
        #expect(try await RemoteFileSystem(client: client).entry(at: "/home/test/work/link").kind == .symlink)
    }

    /// Also on a server that answers the same for folders and junctions, or that is not known to be Windows.
    @Test(arguments: [windows, .init(readlinkOfJunction: 4, pathPrefix: "/C:"), .init()])
    func deletingAFolderLeavesWhatAJunctionLeadsTo(config: FakeSFTPServer.Config) async throws {
        let (server, client) = try await connect(config)
        let files = RemoteFileSystem(client: client)
        try await files.remove(files.entry(at: "/home/test/work"))
        #expect(server.paths(in: "/home/test") == ["/home/test/outside", "/home/test/outside/precious"])
    }

    @Test(arguments: [3, 4] as [UInt32], [windows, .init()])
    func aJunctionThatCannotBeDeletedIsNotEntered(status: UInt32, config: FakeSFTPServer.Config) async throws {
        var config = config
        config.failRmdir = ["/home/test/work/link": status]
        let (server, client) = try await connect(config)
        let files = RemoteFileSystem(client: client)
        // Without its permission error, a server that is not Windows says nothing that tells them apart.
        guard status == 3 || !config.pathPrefix.isEmpty else { return }
        await #expect(throws: SFTPError.self) { try await files.remove(files.entry(at: "/home/test/work")) }
        #expect(server.node("/home/test/outside/precious")?.data == [7])
        #expect(server.node("/home/test/work/link") != nil)
    }

    @Test func aFolderThatMayNotBeDeletedKeepsItsContents() async throws {
        let (server, client) = try await connect(.init(failRmdir: ["/home/test/work": 3]))
        let files = RemoteFileSystem(client: client)
        await #expect(throws: SFTPError.permissionDenied("")) { try await files.remove(files.entry(at: "/home/test/work")) }
        #expect(server.node("/home/test/work/sub/f") != nil)
    }

    /// The pane may show a folder that is a link by now.
    @Test func aFolderThatBecameALinkIsNotEmptied() async throws {
        let (server, client) = try await connect(.init())
        let files = RemoteFileSystem(client: client)
        let sub = try await files.entry(at: "/home/test/work/sub")
        server.addSymlink("/home/test/work/sub", target: "/home/test/outside")
        await #expect(throws: SFTPError.self) { try await files.remove(sub) }
        #expect(server.node("/home/test/outside/precious")?.data == [7])
    }

    @Test func aMergeNeverWritesThroughAJunction() async throws {
        let (server, client) = try await connect()
        let result = await run(TransferRequest(
            source: .local, sourcePath: try folder(["link/precious"]), destination: .remote(client), destinationDirectory: "/home/test"
        ))
        #expect(result?.state == .failed(.destinationExists("/home/test/work/link")))
        #expect(server.node("/home/test/outside/precious")?.data == [7])
    }

    @Test func aDownloadLeavesJunctionsOut() async throws {
        let (_, client) = try await connect()
        let to = try makeTempDirectory()
        let result = await run(TransferRequest(
            source: .remote(client), sourcePath: "/home/test/work", destination: .local, destinationDirectory: to.path
        ))
        #expect(result?.state == .completed && result?.skippedSymlinks == ["link"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: to.path + "/work") == ["sub"])
    }

    @Test func aFolderTakesThePlaceOfAJunction() async throws {
        let (server, client) = try await connect()
        server.addJunction("/home/test/other/work", target: "/home/test/outside")
        server.addDirectory("/home/test/other")
        let script = ConflictScript([ConflictDecision(.overwrite)])
        let queue = TransferQueue(client: nil, conflictHandler: script.handler)
        let result = await queue.wait(for: queue.enqueue(TransferRequest(
            source: .local, sourcePath: try folder(["a"]), destination: .remote(client), destinationDirectory: "/home/test/other"
        )))
        #expect(result?.state == .completed && script.conflicts.first?.replacesOtherKind == true)
        #expect(server.paths(in: "/home/test/other") == ["/home/test/other/work", "/home/test/other/work/a"])
        #expect(server.node("/home/test/outside/precious")?.data == [7])
    }

    @Test(arguments: [windows, .init()]) func aLinkThatLeadsNowhereIsReplaced(config: FakeSFTPServer.Config) async throws {
        let (server, client) = try await connect(config)
        server.addSymlink("/home/test/a", target: "/home/test/elsewhere")
        server.addSymlink("/home/test/work/a", target: "/home/test/elsewhere")
        for path in ["/home/test", "/home/test/work"] {
            let result = await runAsking(TransferRequest(
                source: .local, sourcePath: try folder(["a"]) + (path == "/home/test" ? "/a" : ""), destination: .remote(client),
                destinationDirectory: "/home/test"
            ))
            #expect(result?.state == .completed)
        }
        #expect(server.node("/home/test/elsewhere") == nil)
        #expect(server.node("/home/test/a")?.kind == .file && server.node("/home/test/work/a")?.kind == .file)
    }

    private func runAsking(_ request: TransferRequest) async -> TransferProgress? {
        let queue = TransferQueue(client: nil, conflictHandler: { _ in ConflictDecision(.overwrite) })
        return await queue.wait(for: queue.enqueue(request))
    }
}
