import Foundation

/// A connection typed in the search field: `ssh user@host -p 2222`, `user@host:2222`, `host`.
public struct QuickConnectTarget: Hashable, Sendable {
    public var username: String?
    public var address: String
    public var port: Int?

    public init(username: String? = nil, address: String, port: Int? = nil) {
        self.username = username
        self.address = address
        self.port = port
    }

    /// `user@host:port` style title for a session tab.
    public var title: String {
        var text = address
        if let username { text = "\(username)@\(text)" }
        if let port, port != EffectiveConfig.defaultPort { text += ":\(port)" }
        return text
    }

    /// Parses the field text. Returns nil for text that cannot be a host (spaces left over,
    /// unknown flags, bad port). Only `-p` and `-l` are understood.
    public static func parse(_ text: String) -> QuickConnectTarget? {
        guard let options = Options(text), var host = options.destination else { return nil }
        var username = options.username
        if let at = host.lastIndex(of: "@") {
            let user = String(host[..<at])
            guard !user.isEmpty else { return nil }
            username = username ?? user
            host = String(host[host.index(after: at)...])
        }
        guard let (address, port) = splitPort(host) else { return nil }
        guard !address.isEmpty, address.allSatisfy({ !$0.isWhitespace && $0 != "/" }) else { return nil }
        return QuickConnectTarget(username: username, address: address, port: options.port ?? port)
    }

    /// `ssh` flags and the single destination token.
    private struct Options {
        var username: String?
        var port: Int?
        var destination: String?

        init?(_ text: String) {
            var tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
            if tokens.first == "ssh" { tokens.removeFirst() }
            var iterator = tokens.makeIterator()
            while let token = iterator.next() {
                switch token {
                case "-p":
                    guard let value = iterator.next(), let port = QuickConnectTarget.port(value) else { return nil }
                    self.port = port
                case "-l":
                    guard let value = iterator.next() else { return nil }
                    username = value
                case _ where token.hasPrefix("-"):
                    return nil
                default:
                    guard destination == nil else { return nil }
                    destination = token
                }
            }
            if destination?.isEmpty ?? true { return nil }
        }
    }

    /// Splits `host:port` and `[v6]:port`; a bare IPv6 literal keeps its colons.
    private static func splitPort(_ host: String) -> (String, Int?)? {
        if host.hasPrefix("[") {
            guard let close = host.firstIndex(of: "]") else { return nil }
            let inner = String(host[host.index(after: host.startIndex)..<close])
            let rest = host[host.index(after: close)...]
            if rest.isEmpty { return (inner, nil) }
            guard rest.hasPrefix(":"), let parsed = port(String(rest.dropFirst())) else { return nil }
            return (inner, parsed)
        }
        guard host.filter({ $0 == ":" }).count == 1, let colon = host.firstIndex(of: ":") else { return (host, nil) }
        guard let parsed = port(String(host[host.index(after: colon)...])) else { return nil }
        return (String(host[..<colon]), parsed)
    }

    private static func port(_ text: String) -> Int? {
        guard let value = Int(text), (1...65_535).contains(value) else { return nil }
        return value
    }
}
