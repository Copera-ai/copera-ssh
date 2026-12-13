import Darwin
import Foundation
@testable import SSHTransport
import Testing

@Suite struct SweepTests {
    /// The pid of a process that has exited and been reaped.
    func deadPID() throws -> pid_t {
        let pid = try Spawner.spawn(path: "/usr/bin/true", argv: ["/usr/bin/true"], environment: [:]) { _ in }
        Spawner.reap(pid)
        return pid
    }

    @Test func removesOnlyArtifactsOfDeadProcesses() throws {
        let paths = TestSupport.makeRoot()
        defer { TransportPaths.remove(paths.root) }
        let fm = FileManager.default
        let dead = try deadPID()
        let me = getpid()
        let sleeper = try Spawner.spawn(path: "/bin/sleep", argv: ["/bin/sleep", "30"], environment: [:]) { _ in }
        defer {
            kill(sleeper, SIGKILL)
            Spawner.reap(sleeper)
        }
        for name in ["a\(dead)", "g\(dead)", "a\(sleeper)", "g\(me)", "notes"] {
            fm.createFile(atPath: "\(paths.root)/\(name)", contents: nil)
        }
        for name in ["\(dead)-0a0b0c0d", "\(sleeper)-01020304", "\(me)-aabbccdd", "legacy"] {
            try fm.createDirectory(atPath: "\(paths.root)/s/\(name)", withIntermediateDirectories: true)
        }
        // A socket whose listener is gone, a live listener, and a plain file.
        let staleFD = try UnixSocket.listen("\(paths.root)/c/stale")
        close(staleFD)
        let liveFD = try UnixSocket.listen("\(paths.root)/c/live")
        defer { close(liveFD) }
        fm.createFile(atPath: "\(paths.root)/c/file", contents: nil)

        let removed = Set(paths.sweepStaleArtifacts().map { String($0.dropFirst(paths.root.count + 1)) })
        #expect(removed == ["a\(dead)", "g\(dead)", "s/\(dead)-0a0b0c0d", "c/stale"])
        #expect(TestSupport.processExists(sleeper), "the sweep never signals a process")
        for kept in ["a\(sleeper)", "g\(me)", "notes", "s/\(sleeper)-01020304", "s/\(me)-aabbccdd", "s/legacy", "c/live", "c/file"] {
            #expect(fm.fileExists(atPath: "\(paths.root)/\(kept)"), "\(kept) kept")
        }
    }

    @Test func transportSweepsOnInit() throws {
        let paths = TestSupport.makeRoot()
        defer { TransportPaths.remove(paths.root) }
        let dead = try deadPID()
        try FileManager.default.createDirectory(atPath: "\(paths.root)/s/\(dead)-11111111", withIntermediateDirectories: true)
        _ = OpenSSHTransport(helpers: TestSupport.helpers, knownHosts: InMemoryKnownHostsStore(), paths: paths)
        #expect(!FileManager.default.fileExists(atPath: "\(paths.root)/s/\(dead)-11111111"))
    }

    @Test func publicFingerprintsMatchTheKeysModule() throws {
        let key = try SSHPrivateKey.generate(.ed25519)
        #expect(PublicKeyFingerprint.sha256(of: key.publicKeyBlob) == key.fingerprintSHA256)
        #expect(PublicKeyFingerprint.md5(of: key.publicKeyBlob) == key.fingerprintMD5)
        #expect(PublicKeyFingerprint.sha256(base64: key.publicKeyBlob.base64EncodedString()) == key.fingerprintSHA256)
        #expect(PublicKeyFingerprint.sha256(base64: "not base64!") == nil)
    }
}
