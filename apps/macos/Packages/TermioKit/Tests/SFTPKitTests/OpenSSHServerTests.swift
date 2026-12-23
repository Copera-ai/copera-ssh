import Darwin
import Foundation
@testable import SFTPKit
import Testing

private let openSSHServer = "/usr/libexec/sftp-server"

/// Overwriting against OpenSSH's own sftp-server, which macOS ships. It is started as a child process
/// and spoken to through pipes: no ssh, no network.
@Suite("Overwriting with OpenSSH's sftp-server", .enabled(if: access(openSSHServer, X_OK) == 0))
struct OpenSSHServerTests {
    private func connect() async throws -> SFTPClient {
        try await SFTPClient.connect(stream: PipeByteStream.spawn(executable: openSSHServer, arguments: [], environment: [:]))
    }

    private func copy(
        _ source: TransferLocation, _ path: URL, _ destination: TransferLocation, _ directory: URL
    ) async -> (TransferState?, TransferConflict?) {
        let script = ConflictScript([ConflictDecision(.overwrite)])
        let queue = TransferQueue(client: nil, conflictHandler: script.handler)
        let result = await queue.wait(for: queue.enqueue(TransferRequest(
            source: source, sourcePath: path.path, destination: destination, destinationDirectory: directory.path
        )))
        return (result?.state, script.conflicts.first)
    }

    @Test func aFileAndAFolderAreReplacedInPlace() async throws {
        let (from, to, client) = (try makeTempDirectory(), try makeTempDirectory(), try await connect())
        for name in ["f", "g"] { try Data([1, 2]).write(to: from.appendingPathComponent(name)) }
        try Data([9]).write(to: to.appendingPathComponent("f"))
        try FileManager.default.createDirectory(at: to.appendingPathComponent("g/sub"), withIntermediateDirectories: true)
        for name in ["f", "g"] {
            let (state, conflict) = await copy(.local, from.appendingPathComponent(name), .remote(client), to)
            #expect(state == .completed && conflict?.stoppingLosesExisting == false)
            #expect(try Data(contentsOf: to.appendingPathComponent(name)) == Data([1, 2]))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: to.path).sorted() == ["f", "g"])
        await client.close()
    }

    @Test func theSameFileIsRefusedOnEverySide() async throws {
        let (dir, one, two) = (try makeTempDirectory(), try await connect(), try await connect())
        let real = dir.appendingPathComponent("real")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
        let file = real.appendingPathComponent("f")
        try Data([1, 2, 3]).write(to: file)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("alias"), withDestinationURL: real)
        let alias = dir.appendingPathComponent("alias/f")
        let refused = TransferState.failed(.failure("\u{201C}f\u{201D} is the same file on both sides, so it was not overwritten"))
        // As on a server that cannot rename over a file.
        for client in [one, two] { await client.writeDirectly() }
        let pairs: [(TransferLocation, TransferLocation)] = [
            (.remote(one), .remote(two)), (.local, .remote(two)), (.local, .local),
        ]
        for (source, destination) in pairs {
            #expect(await copy(source, alias, destination, real).0 == refused)
        }
        // Here the copy is made beside the file, which takes no harm.
        #expect(await copy(.remote(one), alias, .local, real).0 == .completed)
        #expect(try Data(contentsOf: file) == Data([1, 2, 3]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: real.path) == ["f"])
        for client in [one, two] { await client.close() }
    }
}
