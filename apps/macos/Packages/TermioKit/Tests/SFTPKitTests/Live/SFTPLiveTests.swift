import Foundation
@testable import SFTPKit
import Testing

/// Live tests against the dev sshd. Run with `TERMIO_LIVE_SSH=1` after
/// `docker compose -f deploy/compose.dev.yml up -d sshd`. `SFTPKIT_LIVE_BYTES` overrides the
/// size of the large round trip (default 1 GiB).
@Suite("SFTP live (dev sshd)", .enabled(if: LiveSSH.enabled), .serialized)
struct SFTPLiveTests {
    private static let largeSize = Int(ProcessInfo.processInfo.environment["SFTPKIT_LIVE_BYTES"] ?? "") ?? 1 << 30

    /// Runs `body` with a client over a fresh shared connection and a unique remote directory.
    private func withClient(_ body: (LiveSSH, SFTPClient, String) async throws -> Void) async throws {
        let live = try await LiveSSH.start()
        do {
            let client = try await SFTPClient.connect(using: live.channel())
            let base = RemotePath.join(try await client.homeDirectory(), "sftpkit-live-\(UUID().uuidString.prefix(8))")
            try await client.mkdir(base)
            do {
                try await body(live, client, base)
            } catch {
                try? await RemoteFileSystem.removeTree(base, kind: .directory, client: client)
                throw error
            }
            try await RemoteFileSystem.removeTree(base, kind: .directory, client: client)
            await client.close()
        } catch {
            await live.stop()
            throw error
        }
        await live.stop()
    }

    @Test func operationsOverTheSharedConnectionNeedNoSecondPrompt() async throws {
        try await withClient { live, client, base in
            #expect(live.askpassPrompts == 1, "only the shared connection authenticated")
            #expect(await client.hasExtension("posix-rename@openssh.com"))
            #expect(await client.limits != nil)
            let remote = RemoteFileSystem(client: client)
            try await remote.makeDirectory(RemotePath.join(base, "dir"))
            let local = try makeTempDirectory().appendingPathComponent("hello.txt")
            try Data("hello".utf8).write(to: local)
            try await client.upload(local.path, to: RemotePath.join(base, "dir/hello.txt"))
            try await remote.rename(RemotePath.join(base, "dir/hello.txt"), to: RemotePath.join(base, "dir/renamed.txt"))
            try await remote.setPermissions(RemotePath.join(base, "dir/renamed.txt"), mode: 0o600)
            let entries = try await remote.list(RemotePath.join(base, "dir"))
            #expect(entries.map(\.name) == ["renamed.txt"])
            #expect(entries.first?.permissionsString == "-rw-------")
            #expect(entries.first?.size == 5)
            await #expect(throws: SFTPError.self) { try await client.mkdir(RemotePath.join(base, "dir")) }
            let dir = try await remote.entry(at: RemotePath.join(base, "dir"))
            try await remote.remove(dir)
            #expect(try await remote.list(base).isEmpty)
            #expect(try await client.statvfs(base).availableBytes > 0)
            #expect(live.askpassPrompts == 1)
        }
    }

    @Test func largeFileRoundTripKeepsItsChecksum() async throws {
        try await withClient { _, client, base in
            let dir = try makeTempDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let source = dir.appendingPathComponent("large.bin")
            let back = dir.appendingPathComponent("large.back")
            let digest = try LiveFiles.makeRandomFile(source, size: Self.largeSize)
            let remote = RemotePath.join(base, "large.bin")
            let clock = ContinuousClock()

            let upStart = clock.now
            let sent = try await client.upload(source.path, to: remote)
            let upTime = clock.now - upStart
            #expect(sent == Int64(Self.largeSize))
            try FileManager.default.removeItem(at: source)

            let downStart = clock.now
            let received = try await client.download(remote, to: back.path)
            let downTime = clock.now - downStart
            #expect(received == Int64(Self.largeSize))
            #expect(try LiveFiles.sha256(back) == digest)
            let up = LiveFiles.megabytesPerSecond(sent, upTime)
            let down = LiveFiles.megabytesPerSecond(received, downTime)
            print("SFTPKit live throughput: \(Self.largeSize >> 20) MiB, up \(Int(up)) MB/s, down \(Int(down)) MB/s")
        }
    }

    @Test func recursiveDirectoryRoundTrip() async throws {
        try await withClient { _, client, base in
            let dir = try makeTempDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let tree = dir.appendingPathComponent("tree")
            try FileManager.default.createDirectory(at: tree.appendingPathComponent("a/b/c"), withIntermediateDirectories: true)
            var digests: [String: String] = [:]
            for (index, path) in ["one.bin", "a/two.bin", "a/b/three.bin", "a/b/c/four.bin", ".hidden"].enumerated() {
                digests[path] = try LiveFiles.makeRandomFile(tree.appendingPathComponent(path), size: 1000 + index * 300_000)
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: tree.appendingPathComponent("a/b").path)
            let queue = TransferQueue(client: client)
            let up = await queue.enqueue(TransferRequest(direction: .upload, sourcePath: tree.path, destinationDirectory: base))
            let upResult = await queue.wait(for: up)
            #expect(upResult?.state == .completed && upResult?.filesDone == 5)
            #expect(try await client.stat(RemotePath.join(base, "tree/a/b")).permissions.map { $0 & 0o777 } == 0o750)

            let back = dir.appendingPathComponent("back")
            try FileManager.default.createDirectory(at: back, withIntermediateDirectories: true)
            let down = await queue.enqueue(TransferRequest(direction: .download, sourcePath: RemotePath.join(base, "tree"), destinationDirectory: back.path))
            #expect(await queue.wait(for: down)?.state == .completed)
            for (path, digest) in digests {
                #expect(try LiveFiles.sha256(back.appendingPathComponent("tree/\(path)")) == digest, "\(path)")
            }
        }
    }

    @Test func cancelMidTransferRemovesThePartialFile() async throws {
        try await withClient { _, client, base in
            let dir = try makeTempDirectory()
            defer { try? FileManager.default.removeItem(at: dir) }
            let source = dir.appendingPathComponent("cancel.bin")
            _ = try LiveFiles.makeRandomFile(source, size: 512 << 20)
            // A small window keeps the transfer slow enough to cancel in the middle.
            let options = TransferQueueOptions(tuning: .init(window: 1, chunkSize: 32768), progressInterval: .zero)
            let queue = TransferQueue(client: client, options: options)
            let updates = await queue.updates()
            let id = await queue.enqueue(TransferRequest(direction: .upload, sourcePath: source.path, destinationDirectory: base))
            for await snapshot in updates where snapshot.id == id && snapshot.bytesDone > 4 << 20 {
                await queue.cancel(id)
                break
            }
            let final = await queue.wait(for: id)
            #expect(final?.state == .cancelled)
            #expect((final?.bytesDone ?? 0) < Int64(512 << 20))
            #expect(try await client.lstatIfExists(RemotePath.join(base, "cancel.bin")) == nil)
            #expect(try await client.realpath(".").hasPrefix("/"), "the session survives the cancel")
        }
    }

    /// Two separate shared connections to the same sshd stand in for two hosts.
    @Test func serverToServerCopiesAcrossHostsAndWithinOne() async throws {
        let size = min(Self.largeSize, 256 << 20)
        try await withClient { _, clientA, base in
            let other = try await LiveSSH.start()
            do {
                let clientB = try await SFTPClient.connect(using: other.channel())
                try await clientB.mkdir(base + "-b")
                try await crossCopy(from: clientA, to: clientB, base: base, size: size)
                try? await RemoteFileSystem.removeTree(base + "-b", kind: .directory, client: clientB)
                await clientB.close()
            } catch {
                await other.stop()
                throw error
            }
            await other.stop()
        }
    }

    private func crossCopy(from clientA: SFTPClient, to clientB: SFTPClient, base: String, size: Int) async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("x.bin")
        let digest = try LiveFiles.makeRandomFile(source, size: size)
        try await clientA.mkdir(RemotePath.join(base, "tree"))
        try await clientA.upload(source.path, to: RemotePath.join(base, "tree/x.bin"))
        try await clientA.symlink(target: "x.bin", link: RemotePath.join(base, "tree/link"))
        let queue = TransferQueue(client: clientA)
        let clock = ContinuousClock()
        let start = clock.now
        let cross = await queue.wait(for: queue.enqueue(TransferRequest(
            source: .remote(clientA), sourcePath: RemotePath.join(base, "tree"), destination: .remote(clientB), destinationDirectory: base + "-b"
        )))
        let crossTime = clock.now - start
        #expect(cross?.state == .completed && cross?.skippedSymlinks == ["link"])
        let sameStart = clock.now
        let same = await queue.wait(for: queue.enqueue(TransferRequest(
            direction: .remoteCopy, sourcePath: RemotePath.join(base, "tree/x.bin"), destinationDirectory: base
        )))
        let sameTime = clock.now - sameStart
        #expect(same?.state == .completed)
        for (client, path) in [(clientB, base + "-b/tree/x.bin"), (clientA, RemotePath.join(base, "x.bin"))] {
            let back = dir.appendingPathComponent("back.bin")
            try await client.download(path, to: back.path)
            #expect(try LiveFiles.sha256(back) == digest, "\(path)")
        }
        let crossRate = Int(LiveFiles.megabytesPerSecond(Int64(size), crossTime))
        let sameRate = Int(LiveFiles.megabytesPerSecond(Int64(size), sameTime))
        print("SFTPKit live server-to-server: \(size >> 20) MiB, cross-host \(crossRate) MB/s, same host \(sameRate) MB/s")
    }

    @Test func standaloneConnectionCreatesAndSharesItsOwnConnection() async throws {
        let live = try LiveSSH.prepare()
        do {
            try await standaloneChecks(live)
        } catch {
            await live.stop() // never leave the persisted ssh behind
            throw error
        }
        await live.stop()
    }

    private func standaloneChecks(_ live: LiveSSH) async throws {
        await #expect(throws: SFTPError.self, "reuse mode refuses to dial without a shared connection") {
            _ = try await SFTPClient.connect(using: live.channel(.reuseExisting))
        }
        let client = try await SFTPClient.connect(using: live.channel(.createIfNeeded, persist: "30"))
        #expect(try await client.realpath(".").hasPrefix("/"))
        #expect(live.askpassPrompts == 1)
        await client.close()
        #expect(await live.channel().isSharedConnectionRunning(), "ControlPersist keeps it for a terminal")
        let second = try await SFTPClient.connect(using: live.channel(.reuseExisting))
        #expect(try await second.realpath(".").hasPrefix("/"))
        #expect(live.askpassPrompts == 1, "reusing it prompts nothing")
        await second.close()
    }

    @Test func lostConnectionIsReported() async throws {
        let live = try await LiveSSH.start()
        let connected = try? await SFTPClient.connect(using: live.channel())
        await live.stop()
        let client = try #require(connected) // -O exit kills the shared connection under the session
        for _ in 0 ..< 100 where await client.isConnected {
            try await Task.sleep(for: .milliseconds(30))
        }
        await #expect { try await client.realpath(".") } throws: { error in
            (error as? SFTPError)?.isConnectionLoss == true
        }
    }
}
