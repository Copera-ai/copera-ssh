import Foundation
import SSHTransport
import TermioCore

/// Parsed OpenSSH `known_hosts` text: the entries that can be imported and what was skipped.
struct KnownHostsParseResult: Sendable, Equatable {
    var entries: [KnownHostEntry] = []
    /// Hashed host names (`|1|salt|hash`): the host cannot be recovered.
    var hashed = 0
    /// `@cert-authority` and `@revoked` lines.
    var markers = 0
    /// Wildcard (`*`, `?`) and negated (`!host`) patterns.
    var patterns = 0
    /// Lines that are not `hosts type base64-key`.
    var invalid = 0

    var skipped: Int { hashed + markers + patterns + invalid }
}

/// Reads OpenSSH `known_hosts` files for Known Hosts > Import.
enum KnownHostsFile {
    /// DEBUG-only override of the file path, so tests and automation never touch `~/.ssh`.
    static let debugPathKey = "TermioDebugKnownHostsPath"

    /// `~/.ssh/known_hosts`, or the DEBUG override. Read only when the user clicks Import.
    static func sourceURL(defaults: UserDefaults = .standard) -> URL {
        #if DEBUG
        if let path = defaults.string(forKey: debugPathKey), !path.isEmpty { return URL(fileURLWithPath: path) }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh/known_hosts")
    }

    static func parse(_ text: String) -> KnownHostsParseResult {
        var result = KnownHostsParseResult()
        var seen = Set<KnownHostEntry>()
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if fields[0].hasPrefix("@") {
                result.markers += 1
                continue
            }
            guard fields.count >= 3, isValidKey(type: fields[1], base64: fields[2]) else {
                result.invalid += 1
                continue
            }
            var hosts: [(String, Int)] = []
            var broken = false
            for pattern in fields[0].split(separator: ",").map(String.init) {
                if pattern.hasPrefix("|") {
                    result.hashed += 1
                } else if pattern.hasPrefix("!") || pattern.contains("*") || pattern.contains("?") {
                    result.patterns += 1
                } else if let host = hostAndPort(pattern) {
                    hosts.append(host)
                } else {
                    broken = true
                }
            }
            if broken, hosts.isEmpty {
                result.invalid += 1
                continue
            }
            for (host, port) in hosts {
                let entry = KnownHostEntry(host: host, port: port, keyType: fields[1], publicKey: fields[2])
                if seen.insert(entry).inserted { result.entries.append(entry) }
            }
        }
        return result
    }

    /// `host` → (host, 22); `[host]:port` → (host, port); nil when malformed.
    static func hostAndPort(_ pattern: String) -> (String, Int)? {
        guard pattern.hasPrefix("[") else { return pattern.isEmpty || pattern.contains("]") ? nil : (pattern, 22) }
        guard let close = pattern.firstIndex(of: "]") else { return nil }
        let host = String(pattern[pattern.index(after: pattern.startIndex) ..< close])
        let rest = pattern[pattern.index(after: close)...]
        guard !host.isEmpty else { return nil }
        if rest.isEmpty { return (host, 22) }
        guard rest.hasPrefix(":"), let port = Int(rest.dropFirst()), (1 ... 65535).contains(port) else { return nil }
        return (host, port)
    }

    /// The base64 decodes to an SSH key blob whose embedded type is `type`.
    static func isValidKey(type: String, base64: String) -> Bool {
        guard !type.isEmpty, let blob = Data(base64Encoded: base64), blob.count > 4 else { return false }
        let bytes = [UInt8](blob)
        let length = Int(bytes[0]) << 24 | Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
        guard length > 0, 4 + length <= bytes.count else { return false }
        return String(bytes: bytes[4 ..< 4 + length], encoding: .utf8) == type
    }

    /// Entries not already in the vault (same host, port, type and key).
    static func newEntries(_ entries: [KnownHostEntry], existing: [KnownHost]) -> [KnownHostEntry] {
        let known = Set(existing.map { KnownHostEntry(host: $0.hostPattern, port: $0.port, keyType: $0.keyType, publicKey: $0.publicKey) })
        return entries.filter { !known.contains($0) }
    }

    static func item(_ entry: KnownHostEntry, vault: VaultID) -> KnownHost {
        KnownHost(vaultID: vault, hostPattern: entry.host, port: entry.port, keyType: entry.keyType, publicKey: entry.publicKey)
    }
}

/// Copy for the import confirmation modal.
enum KnownHostsImportCopy {
    static let maximumListed = 12

    /// One line per new entry (`host  TYPE  SHA256:…`), then what is skipped.
    static func message(fileName: String, result: KnownHostsParseResult, new: [KnownHostEntry]) -> String {
        var lines: [String] = []
        let already = result.entries.count - new.count
        if new.isEmpty {
            lines.append("Nothing new to import from \(fileName).")
        } else {
            lines.append("\(count(new.count, "entry", "entries")) from \(fileName) will be added to this vault:")
            for entry in new.prefix(maximumListed) {
                lines.append("\u{2022} \(entry.hostPattern)  \(entry.displayKeyType)  \(shortFingerprint(entry.fingerprint))")
            }
            if new.count > maximumListed { lines.append("\u{2022} and \(new.count - maximumListed) more") }
        }
        var skipped: [String] = []
        if already > 0 { skipped.append("\(already) already in the vault") }
        if result.hashed > 0 { skipped.append("\(count(result.hashed, "hashed host", "hashed hosts"))") }
        if result.markers > 0 { skipped.append("\(count(result.markers, "@cert-authority / @revoked line", "@cert-authority / @revoked lines"))") }
        if result.patterns > 0 { skipped.append("\(count(result.patterns, "wildcard pattern", "wildcard patterns"))") }
        if result.invalid > 0 { skipped.append("\(count(result.invalid, "unreadable line", "unreadable lines"))") }
        if !skipped.isEmpty { lines.append("Skipped: " + skipped.joined(separator: ", ") + ".") }
        return lines.joined(separator: "\n")
    }

    /// `SHA256:` plus the first 12 characters of the hash.
    static func shortFingerprint(_ fingerprint: String) -> String {
        fingerprint.count > 19 ? String(fingerprint.prefix(19)) + "\u{2026}" : fingerprint
    }

    private static func count(_ value: Int, _ singular: String, _ plural: String) -> String {
        "\(value) \(value == 1 ? singular : plural)"
    }
}
