import Foundation
@testable import SSHTransport

/// Helpers for key tests. Every key used by these tests is generated during the run inside a fresh
/// temporary directory (never `~/.ssh`); passphrases are throwaway test strings.
enum KeyTestSupport {
    static let sshKeygen = "/usr/bin/ssh-keygen"
    static let openssl = "/usr/bin/openssl"
    static let testPassphrase = "correct horse battery staple"

    static var hasOpenSSL: Bool { FileManager.default.isExecutableFile(atPath: openssl) }
    static var liveSSH: Bool { ProcessInfo.processInfo.environment["TERMIO_LIVE_SSH"] == "1" }

    struct ProcessResult {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    /// Runs a tool with an explicit minimal environment; `HOME` points at the temp dir so nothing
    /// under the real home (e.g. `~/.ssh`) is consulted.
    @discardableResult
    static func run(_ tool: String, _ arguments: [String], in directory: URL, extraEnvironment: [String: String] = [:]) throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": directory.path].merging(extraEnvironment) { $1 }
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        let stderr = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return ProcessResult(status: process.terminationStatus,
                             stdout: String(bytes: stdout, encoding: .utf8) ?? "",
                             stderr: String(bytes: stderr, encoding: .utf8) ?? "")
    }

    /// A fresh private temp directory, removed by `cleanup`.
    static func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("termio-keys-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }

    static func cleanup(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// `ssh-keygen -t … -f dir/name`, returns the private key text.
    static func keygen(type: String, bits: Int? = nil, passphrase: String = "", comment: String = "termio-test",
                       extra: [String] = [], name: String = "id", in directory: URL) throws -> String {
        var arguments = ["-q", "-t", type, "-N", passphrase, "-C", comment, "-f", name]
        if let bits { arguments += ["-b", String(bits)] }
        arguments += extra
        let result = try run(sshKeygen, arguments, in: directory)
        guard result.status == 0 else { throw TestFailure("ssh-keygen failed: \(result.stderr)") }
        return try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
    }

    /// `ssh-keygen -l -E sha256 -f <file>` → the `SHA256:…` token.
    static func fingerprint(ofFile name: String, in directory: URL, hash: String = "sha256") throws -> String {
        let result = try run(sshKeygen, ["-l", "-E", hash, "-f", name], in: directory)
        guard result.status == 0 else { throw TestFailure("ssh-keygen -l failed: \(result.stderr)") }
        return String(result.stdout.split(separator: " ")[1])
    }

    /// `ssh-keygen -y` on a private key we wrote: proves OpenSSH can load it.
    static func publicLine(ofPrivateKey text: String, passphrase: String? = nil, in directory: URL) throws -> String {
        let name = "export-\(UUID().uuidString.prefix(6))"
        let url = directory.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let result = try run(sshKeygen, ["-y", "-P", passphrase ?? "", "-f", name], in: directory)
        guard result.status == 0 else { throw TestFailure("ssh-keygen -y failed: \(result.stderr)") }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func write(_ text: String, _ name: String, in directory: URL) throws {
        let url = directory.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func hex(_ text: String) -> [UInt8] {
        PEMKeyFormat.hexBytes(text.filter { !$0.isWhitespace }) ?? []
    }

    static func hexString(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}

struct TestFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// The two-token public line (`type base64`), ignoring the comment.
func publicKeyCore(_ line: String) -> String {
    line.split(separator: " ").prefix(2).joined(separator: " ")
}
