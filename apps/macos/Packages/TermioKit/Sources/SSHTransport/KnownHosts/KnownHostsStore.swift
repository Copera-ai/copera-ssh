import Foundation

/// One trusted host key.
public struct KnownHostEntry: Hashable, Sendable, Codable {
    /// Host name or address as the user typed it (no brackets, no port).
    public var host: String
    public var port: Int
    /// Wire key type, e.g. `ssh-ed25519`, `ecdsa-sha2-nistp256`, `ssh-rsa`.
    public var keyType: String
    /// Base64 of the public key blob, as in a `known_hosts` line.
    public var publicKey: String

    public init(host: String, port: Int, keyType: String, publicKey: String) {
        self.host = host
        self.port = port
        self.keyType = keyType
        self.publicKey = publicKey
    }

    /// `SHA256:…` (unpadded base64), as ssh prints it.
    public var fingerprint: String {
        PublicKeyFingerprint.sha256(base64: publicKey) ?? ""
    }

    /// The type name ssh prints in prompts and warnings (`ED25519`, `ECDSA`, `RSA`, …).
    public var displayKeyType: String { Self.displayName(forWireType: keyType) }

    /// The `known_hosts` pattern: `[host]:port`, or the bare host for port 22. A bare host for
    /// another port would match every port (docs/spikes.md S3), so it is never written.
    public var hostPattern: String { Self.pattern(host: host, port: port) }

    public var line: String { "\(hostPattern) \(keyType) \(publicKey)" }

    static func pattern(host: String, port: Int) -> String {
        port == 22 ? host : "[\(host)]:\(port)"
    }

    static func displayName(forWireType type: String) -> String {
        switch type {
        case "ssh-ed25519", "sk-ssh-ed25519@openssh.com": "ED25519"
        case "ssh-rsa": "RSA"
        case "ssh-dss": "DSA"
        case let type where type.hasPrefix("ecdsa-sha2-") || type.hasPrefix("sk-ecdsa-"): "ECDSA"
        default: type.uppercased()
        }
    }
}

/// Where accepted host keys live. The vault implements this later; `InMemoryKnownHostsStore` is
/// the reference implementation.
public protocol KnownHostsStore: Sendable {
    /// Every key trusted for `host:port`.
    func entries(host: String, port: Int) async -> [KnownHostEntry]
    /// Adds keys (a key already present is not duplicated).
    func save(_ entries: [KnownHostEntry]) async throws
    /// Removes keys for `host:port`; only those of `keyType` (wire type) when given. Used by
    /// "Replace key and connect" after a changed-key warning: the next connect asks again.
    func remove(host: String, port: Int, keyType: String?) async throws
}

public actor InMemoryKnownHostsStore: KnownHostsStore {
    private var all: [KnownHostEntry]

    public init(_ entries: [KnownHostEntry] = []) {
        all = entries
    }

    public func entries(host: String, port: Int) -> [KnownHostEntry] {
        all.filter { $0.host == host && $0.port == port }
    }

    public func save(_ entries: [KnownHostEntry]) {
        for entry in entries where !all.contains(entry) { all.append(entry) }
    }

    public func remove(host: String, port: Int, keyType: String?) {
        all.removeAll { $0.host == host && $0.port == port && (keyType == nil || $0.keyType == keyType) }
    }

    public var allEntries: [KnownHostEntry] { all }
}

/// The per-session `UserKnownHostsFile` (docs/spikes.md S3): rendered from the store, read back
/// after authentication to find the key ssh appended.
struct KnownHostsFile: Sendable {
    let path: String
    let host: String
    let port: Int
    let rendered: [KnownHostEntry]

    /// Writes the store's entries (0600) and returns the session file.
    static func render(_ entries: [KnownHostEntry], host: String, port: Int, to path: String) throws(SystemError) -> KnownHostsFile {
        let text = entries.map(\.line).joined(separator: "\n") + (entries.isEmpty ? "" : "\n")
        guard FileManager.default.createFile(atPath: path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600])
        else { throw .last("create known_hosts") }
        return KnownHostsFile(path: path, host: host, port: port, rendered: entries)
    }

    /// Keys in the file that were not rendered from the store (i.e. accepted during this session).
    func acceptedEntries() -> [KnownHostEntry] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return Self.parse(text, defaultHost: host, port: port).filter { !rendered.contains($0) }
    }

    /// Parses plain `known_hosts` lines. Every entry is attributed to this session's host and port
    /// (ssh only ever appends the host it connected to; aliases after a comma are folded in).
    static func parse(_ text: String, defaultHost: String, port: Int) -> [KnownHostEntry] {
        var result: [KnownHostEntry] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let fields = raw.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count >= 3, !fields[0].hasPrefix("#"), !fields[0].hasPrefix("|"), !fields[0].hasPrefix("@")
            else { continue }
            let entry = KnownHostEntry(host: defaultHost, port: port, keyType: String(fields[1]), publicKey: String(fields[2]))
            if !result.contains(entry) { result.append(entry) }
        }
        return result
    }

    /// The store entry ssh named in `Offending <TYPE> key in <file>:<line>` (1-based line).
    func entry(atLine line: Int) -> KnownHostEntry? {
        rendered.indices.contains(line - 1) ? rendered[line - 1] : nil
    }
}
