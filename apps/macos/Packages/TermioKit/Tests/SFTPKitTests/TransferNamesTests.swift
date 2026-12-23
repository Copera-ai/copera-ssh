import Foundation
@testable import SFTPKit
import Testing

/// Names that one side keeps apart and the other takes for one.
@Suite struct TransferNamesTests {
    private let composed = "caf\u{E9}", decomposed = "cafe\u{301}"

    private func run(_ request: TransferRequest) async -> TransferProgress? {
        let queue = TransferQueue(client: nil, options: .init(conflictPolicy: .always(.overwrite)))
        return await queue.wait(for: queue.enqueue(request))
    }

    @Test(arguments: [false, true]) func filesThatDifferInCaseStayApartOnAMac(isMerge: Bool) async throws {
        let (server, client) = try await connectFake()
        server.addDirectory("/home/test/d")
        server.addFile("/home/test/d/Read", [1])
        server.addFile("/home/test/d/read", [2, 2])
        server.addDirectory("/home/test/d/Sub")
        server.addFile("/home/test/d/Sub/x", [3])
        server.addDirectory("/home/test/d/sub")
        server.addFile("/home/test/d/sub/x", [4])
        let to = try makeTempDirectory()
        if isMerge {
            try FileManager.default.createDirectory(at: to.appendingPathComponent("d"), withIntermediateDirectories: false)
            try Data([9]).write(to: to.appendingPathComponent("d/Read"))
        }
        // A disk that keeps them apart needs no other names.
        let values = try to.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        guard values.volumeSupportsCaseSensitiveNames != true else { return }
        let result = await run(TransferRequest(
            source: .remote(client), sourcePath: "/home/test/d", destination: .local, destinationDirectory: to.path
        ))
        #expect(result?.state == .completed && result?.filesDone == 4)
        #expect(result?.renamed == [RenamedItem(path: "read", name: "read 2"), RenamedItem(path: "sub", name: "sub 2")])
        let contents = try ["Read", "read 2", "Sub/x", "sub 2/x"].map { try Data(contentsOf: to.appendingPathComponent("d/" + $0)) }
        #expect(contents == [Data([1]), Data([2, 2]), Data([3]), Data([4])])
    }

    @Test(arguments: [false, true]) func twoFormsOfOneAccentStayApartOnAMac(isMerge: Bool) async throws {
        let (_, client) = try await connectFake(.init(extraNames: [decomposed]))
        let server = FakeNames(client: client)
        try await server.make("/home/test/d", file: composed)
        let to = try makeTempDirectory()
        if isMerge {
            try FileManager.default.createDirectory(at: to.appendingPathComponent("d"), withIntermediateDirectories: false)
            try Data([9]).write(to: to.appendingPathComponent("d/" + composed))
        }
        let result = await run(TransferRequest(
            source: .remote(client), sourcePath: "/home/test/d", destination: .local, destinationDirectory: to.path
        ))
        #expect(result?.state == .completed && result?.renamed.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: to.path + "/d").count == 2)
    }

    @Test func aServerThatTellsNamesApartKeepsThem() async throws {
        #expect(try await NameRule.distinct(["Read", "read", composed, decomposed]) { .exact }.map { Array($0.utf8) }
            == ["Read", "read", composed, decomposed].map { Array($0.utf8) })
        #expect(try await NameRule.distinct(["Read", "read", composed, decomposed]) { .sensitive } == ["Read", "read", composed, decomposed + " 2"])
        #expect(try await NameRule.distinct(["Read", "read", "Read 2", "READ"]) { .insensitive } == ["Read", "read 3", "Read 2", "READ 4"])
        #expect(try await NameRule.distinct(["a", "b"]) { throw SFTPError.closed } == ["a", "b"])
    }

    @Test func theServerTellsWhetherCaseCounts() async throws {
        let (server, client) = try await connectFake()
        let endpoints = TransferEndpoints(source: .local, destination: .remote(client))
        #expect(try await endpoints.nameRule(in: "/home/test").key("A") == NameRule.exact.key("A"))
        server.addDirectory("/HOME/TEST")
        #expect(try await endpoints.nameRule(in: "/home/test").key("A") == NameRule.insensitive.key("A"))
        let (_, windows) = try await connectFake(.init(pathPrefix: "/C:"))
        let other = TransferEndpoints(source: .local, destination: .remote(windows))
        #expect(try await other.nameRule(in: "/home/test").key("A") == NameRule.insensitive.key("A"))
    }

    @Test func aSizeNoFileCanHaveIsNotAddedUp() async throws {
        let (server, client) = try await connectFake(.init(claimedSizes: ["/home/test/d/a": .max, "/home/test/d/b": .max]))
        server.addDirectory("/home/test/d")
        for name in ["a", "b"] { server.addFile("/home/test/d/" + name, [1]) }
        for path in ["/home/test/d", "/home/test/d/a"] {
            let result = await run(TransferRequest(
                source: .remote(client), sourcePath: path, destination: .local, destinationDirectory: try makeTempDirectory().path
            ))
            #expect(result?.state.isFinished == true)
        }
    }
}

/// Makes files whose names the test server could not keep apart itself.
private struct FakeNames {
    let client: SFTPClient

    func make(_ directory: String, file: String) async throws {
        try await client.mkdir(directory)
        try await client.close(client.open(RemotePath.join(directory, file), flags: [.write, .create]))
    }
}
