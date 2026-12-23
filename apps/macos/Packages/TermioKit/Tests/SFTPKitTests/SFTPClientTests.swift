import Foundation
@testable import SFTPKit
import Testing

func connectFake(_ config: FakeSFTPServer.Config = .init()) async throws -> (FakeSFTPServer, SFTPClient) {
    let server = FakeSFTPServer(config: config)
    let client = try await SFTPClient.connect(stream: server.clientStream)
    return (server, client)
}

/// Another connection to the same machine, like a second host entry for it.
func connectAgain(to server: FakeSFTPServer) async throws -> SFTPClient {
    try await SFTPClient.connect(stream: FakeSFTPServer(config: server.config, machine: server).clientStream)
}

func randomBytes(_ count: Int, seed: UInt64 = 42) -> [UInt8] {
    var generator = SplitMix(seed: seed)
    return (0 ..< count).map { _ in UInt8(truncatingIfNeeded: generator.next()) }
}

struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("sftpkit-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite("Wire format")
struct WireTests {
    @Test func framerSplitsAndJoinsChunks() throws {
        var first = PacketWriter(rawType: FXP.status)
        first.u32(7)
        first.u32(0)
        var second = PacketWriter(rawType: FXP.data)
        second.u32(8)
        second.string([1, 2, 3])
        let bytes = first.finish() + second.finish()
        var framer = PacketFramer()
        var packets: [RawPacket] = []
        for byte in bytes { packets += try framer.append([byte]) }
        #expect(packets.map(\.type) == [FXP.status, FXP.data])
        #expect(packets.map(\.requestID) == [7, 8])
        var whole = PacketFramer()
        #expect(try whole.append(bytes).count == 2)
    }

    @Test func framerRejectsOversizedPacket() {
        var framer = PacketFramer()
        #expect(throws: SFTPError.self) { try framer.append([0x7F, 0, 0, 0, 1]) }
    }

    @Test func attributesRoundTrip() throws {
        let attrs = SFTPAttributes(size: 1 << 40, uid: 1, gid: 2, permissions: 0o100640, atime: 3, mtime: 4)
        var writer = PacketWriter(rawType: FXP.attrs)
        writer.attrs(attrs)
        var reader = ByteReader(writer.finish(), at: 5)
        #expect(try reader.attrs() == attrs)
    }

    @Test func statusCodesMapToErrors() {
        #expect(SFTPError.fromStatus(2, message: "x") == .noSuchFile("x"))
        #expect(SFTPError.fromStatus(3, message: "") == .permissionDenied(""))
        #expect(SFTPError.fromStatus(4, message: "m") == .failure("m"))
        #expect(SFTPError.fromStatus(8, message: "") == .unsupported(""))
        #expect(SFTPError.fromStatus(42, message: "?") == .status(code: 42, message: "?"))
        #expect(SFTPError.connectionLost(exitStatus: 255, stderr: "").isConnectionLoss)
    }
}

@Suite("SFTPClient against the fake server")
struct SFTPClientTests {
    @Test func handshakeReadsExtensionsAndLimits() async throws {
        let (_, client) = try await connectFake()
        #expect(await client.serverVersion == 3)
        #expect(await client.hasExtension("posix-rename@openssh.com"))
        #expect(await client.limits?.maxRead == 65536)
        #expect(try await client.homeDirectory() == "/home/test")
        #expect(try await client.realpath("a/../b") == "/home/test/b")
        #expect(try await client.statvfs("/").availableBytes == 400 * 4096)
        await client.close()
    }

    @Test func listingSpansSeveralReaddirBatchesAndResolvesSymlinks() async throws {
        let (server, client) = try await connectFake()
        for index in 0 ..< 5 { server.addFile("/home/test/f\(index)", randomBytes(10 + index)) }
        server.addDirectory("/home/test/dir")
        server.addSymlink("/home/test/link", target: "dir")
        server.addFile("/home/test/.hidden", [1])
        let entries = try await RemoteFileSystem(client: client).list("/home/test")
        #expect(entries.count == 8)
        #expect(!entries.contains { $0.name == "." || $0.name == ".." })
        let link = try #require(entries.first { $0.name == "link" })
        #expect(link.kind == .symlink && link.symlinkTarget == "dir" && link.targetIsDirectory && link.isNavigable)
        #expect(entries.first { $0.name == "f3" }?.size == 13)
        #expect(entries.first { $0.name == "dir" }?.permissionsString == "drwxr-xr-x")
        #expect(entries.first { $0.name == ".hidden" }?.isHidden == true)
        #expect(server.stats.requests.count { $0 == FXP.readdir } > 2)
        #expect(server.openHandles == 0)
    }

    @Test func errorsAreTyped() async throws {
        let (server, client) = try await connectFake(.init(failPaths: ["/home/test/secret": 3]))
        await #expect(throws: SFTPError.noSuchFile("no such file")) { try await client.stat("/nope") }
        await #expect(throws: SFTPError.permissionDenied("injected")) { try await client.stat("/home/test/secret") }
        server.addDirectory("/home/test/d")
        await #expect(throws: SFTPError.failure("exists")) { try await client.mkdir("/home/test/d") }
        await #expect(throws: SFTPError.self) { try await client.rmdir("/home/test") }
    }

    @Test func renameChmodAndRemove() async throws {
        let (server, client) = try await connectFake()
        server.addFile("/home/test/a", [1])
        server.addFile("/home/test/b", [2, 2])
        await #expect(throws: SFTPError.failure("target exists")) { try await client.rename("/home/test/a", to: "/home/test/b") }
        try await client.posixRename("/home/test/a", to: "/home/test/b")
        #expect(server.node("/home/test/b")?.data == [1])
        #expect(server.node("/home/test/a") == nil)
        try await client.chmod("/home/test/b", mode: 0o600)
        #expect(server.node("/home/test/b")?.mode == FileMode.regular | 0o600)
        try await client.symlink(target: "/home/test/b", link: "/home/test/l")
        #expect(try await client.readlink("/home/test/l") == "/home/test/b")
        try await client.remove("/home/test/b")
        #expect(server.node("/home/test/b") == nil)
    }

    @Test func pipelinedDownloadAcceptsOutOfOrderReplies() async throws {
        let data = randomBytes(300_000)
        let (server, client) = try await connectFake(.init(reverseBatch: 8))
        server.addFile("/home/test/big", data)
        let dir = try makeTempDirectory()
        let local = dir.appendingPathComponent("big").path
        let total = try await client.download("/home/test/big", to: local, tuning: .init(window: 8, chunkSize: 16384))
        #expect(total == Int64(data.count))
        #expect(try [UInt8](Data(contentsOf: URL(fileURLWithPath: local))) == data)
        #expect(server.stats.largestBatch >= 8, "the server saw 8 READs in flight at once")
        #expect(server.openHandles == 0)
    }

    @Test func pipelinedUploadAcceptsOutOfOrderReplies() async throws {
        let data = randomBytes(200_001, seed: 7)
        let (server, client) = try await connectFake(.init(reverseBatch: 6))
        let dir = try makeTempDirectory()
        let local = dir.appendingPathComponent("up").path
        try Data(data).write(to: URL(fileURLWithPath: local))
        let total = try await client.upload(local, to: "/home/test/up", mode: 0o640, tuning: .init(window: 6, chunkSize: 10000))
        #expect(total == Int64(data.count))
        #expect(server.node("/home/test/up")?.data == data)
        #expect(server.node("/home/test/up")?.mode == FileMode.regular | 0o640)
        #expect(server.stats.largestBatch >= 6)
        #expect(server.stats.fsyncs == 1)
    }

    @Test func shortReadsAreReRequested() async throws {
        let data = randomBytes(100_000, seed: 3)
        let (server, client) = try await connectFake(.init(maxReadReply: 1000))
        server.addFile("/home/test/short", data)
        let local = try makeTempDirectory().appendingPathComponent("short").path
        try await client.download("/home/test/short", to: local)
        #expect(try [UInt8](Data(contentsOf: URL(fileURLWithPath: local))) == data)
    }

    @Test func chunkIsClampedToServerLimits() async throws {
        let (_, client) = try await connectFake()
        let planned = await client.plan(.init(window: nil, chunkSize: 1 << 20), limit: 65536)
        #expect(planned.chunk == 65536 && planned.window == 16)
        let noLimits = await client.plan(.automatic, limit: nil)
        #expect(noLimits.chunk == 32768 && noLimits.window == 64)
    }

    @Test func cancellingADownloadFailsWithCancellationAndClosesTheHandle() async throws {
        let (server, client) = try await connectFake(.init(stallReadsFrom: 65536))
        server.addFile("/home/test/stall", randomBytes(1 << 20))
        let local = try makeTempDirectory().appendingPathComponent("stall").path
        let task = Task {
            try await client.download("/home/test/stall", to: local, tuning: .init(window: 4, chunkSize: 16384))
        }
        while await client.pendingRequestCount < 4 { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await client.pendingRequestCount == 0)
        #expect(server.openHandles == 0)
        #expect(try await client.realpath(".") == "/home/test", "the session survives a cancelled transfer")
    }

    @Test func droppedConnectionFailsPendingRequests() async throws {
        let (_, client) = try await connectFake(.init(dropAfterRequests: 3)) // INIT, limits, REALPATH
        _ = try await client.realpath(".")
        await #expect { try await client.stat("/home/test") } throws: { error in
            (error as? SFTPError)?.isConnectionLoss == true
        }
        #expect(await client.isConnected == false)
        await #expect(throws: SFTPError.self) { try await client.realpath(".") }
    }
}

@Suite("OpenSSH subsystem arguments")
struct SubsystemArgumentTests {
    @Test func callerOptionsComeFirstAndDefaultsDoNotOverrideThem() {
        let channel = OpenSSHSubsystemChannel(
            destination: "u@h", port: 2200, controlPath: "/t/c", sharing: .reuseExisting,
            options: ["UserKnownHostsFile=/k", "IdentityFile=/id.pub"], environment: ["SSH_AUTH_SOCK": "/agent", "X": "1"]
        )
        let args = channel.subsystemArguments()
        #expect(Array(args.prefix(6)) == ["-F", "none", "-o", "UserKnownHostsFile=/k", "-o", "IdentityFile=/id.pub"])
        #expect(!args.contains("UserKnownHostsFile=/dev/null") && !args.contains("IdentityFile=none"))
        #expect(args.contains("ControlPath=/t/c") && args.contains("Port=2200") && args.contains("ControlMaster=no"))
        #expect(args.contains("GlobalKnownHostsFile=/dev/null") && args.contains("IdentityAgent=none"))
        #expect(!args.contains { $0.hasPrefix("ControlPersist") })
        #expect(Array(args.suffix(3)) == ["-s", "u@h", "sftp"])
        let env = channel.processEnvironment()
        #expect(env["SSH_AUTH_SOCK"] == nil && env["X"] == "1" && env["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")
    }

    @Test func standaloneModePersistsAndDisablesDefaultKeys() {
        let args = OpenSSHSubsystemChannel(destination: "u@h", controlPath: "/c", sharing: .createIfNeeded).subsystemArguments()
        #expect(args.contains("ControlMaster=auto") && args.contains("ControlPersist=60") && args.contains("IdentityFile=none"))
    }
}
