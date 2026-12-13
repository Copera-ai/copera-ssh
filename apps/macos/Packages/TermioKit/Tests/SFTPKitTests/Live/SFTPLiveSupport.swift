import CryptoKit
import Darwin
import Foundation
@testable import SFTPKit

/// A shared SSH connection to the dev sshd (deploy/compose.dev.yml, 127.0.0.1:2222, user `pw`),
/// created the way the spike did: `ssh -f -N -o ControlMaster=yes` with a scripted askpass.
/// Never touches ~/.ssh or the user's agent; everything lives in a private temp directory.
struct LiveSSH {
    static let enabled = ProcessInfo.processInfo.environment["TERMIO_LIVE_SSH"] == "1"
    static let destination = "pw@127.0.0.1"
    static let port = 2222
    /// Dev-only credential of deploy/dev-sshd (documented in its README).
    static let password = "termio-dev-pw"

    let root: URL
    let controlPath: String
    let askpassLog: URL

    /// Options shared by every ssh call of the test (most specific first).
    var options: [String] {
        [
            "UserKnownHostsFile=\(root.path)/known_hosts",
            "StrictHostKeyChecking=accept-new",
            "PubkeyAuthentication=no",
            "PreferredAuthentications=password,keyboard-interactive",
            "NumberOfPasswordPrompts=1",
            "ConnectTimeout=5",
        ]
    }

    var environment: [String: String] {
        [
            "SSH_ASKPASS": root.appendingPathComponent("askpass.sh").path,
            "SSH_ASKPASS_REQUIRE": "force",
            "SFTPKIT_TEST_PW": Self.password,
            "SFTPKIT_ASKPASS_LOG": askpassLog.path,
        ]
    }

    func channel(_ sharing: OpenSSHSubsystemChannel.ConnectionSharing = .reuseExisting, persist: String = "60") -> OpenSSHSubsystemChannel {
        OpenSSHSubsystemChannel(
            destination: Self.destination, port: Self.port, controlPath: controlPath, sharing: sharing,
            controlPersist: persist, options: options, environment: environment
        )
    }

    var askpassPrompts: Int {
        ((try? String(contentsOf: askpassLog, encoding: .utf8)) ?? "").split(separator: "\n").count
    }

    /// Prepares the private directory and the askpass script (no connection yet).
    static func prepare() throws -> LiveSSH {
        // $TMPDIR is ~49 chars; ssh appends 17 while binding, so keep the socket path short.
        let tag = String(UUID().uuidString.prefix(6)).lowercased()
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("sk\(tag)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let script = """
        #!/bin/sh
        printf '%s\\n' "$1" >> "$SFTPKIT_ASKPASS_LOG"
        case "$1" in
          *assword*) printf '%s\\n' "$SFTPKIT_TEST_PW" ;;
          *) exit 1 ;;
        esac
        """
        let askpass = root.appendingPathComponent("askpass.sh")
        try Data(script.utf8).write(to: askpass)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: askpass.path)
        let log = root.appendingPathComponent("askpass.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        return LiveSSH(root: root, controlPath: root.appendingPathComponent("c").path, askpassLog: log)
    }

    /// Prepares and starts the shared connection (the "terminal tab").
    static func start() async throws -> LiveSSH {
        let live = try prepare()
        let base = live.channel().baseArguments()
        let status = try run(base + ["-o", "ControlMaster=yes", "-o", "ControlPersist=yes", "-f", "-N", destination], env: live.channel().processEnvironment())
        guard status == 0 else { throw SFTPError.noConnection("master ssh exited \(status)") }
        return live
    }

    func stop() async {
        _ = await channel().stopSharedConnection()
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    static func run(_ args: [String], env: [String: String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = args
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
}

enum LiveFiles {
    /// Writes `size` random bytes and returns their SHA-256 (hex).
    static func makeRandomFile(_ url: URL, size: Int) throws -> String {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 4 << 20)
        var left = size
        while left > 0 {
            let count = min(left, buffer.count)
            buffer.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, count) }
            let chunk = Data(buffer[0 ..< count])
            hasher.update(data: chunk)
            try handle.write(contentsOf: chunk)
            left -= count
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 4 << 20), !data.isEmpty { hasher.update(data: data) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func megabytesPerSecond(_ bytes: Int64, _ duration: Duration) -> Double {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        return Double(bytes) / 1_048_576 / max(seconds, 0.000_001)
    }
}
