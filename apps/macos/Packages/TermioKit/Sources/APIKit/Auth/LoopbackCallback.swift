import Foundation
import TermioCore

/// What the browser brought back: an authorization code, or an OAuth `error` code.
enum CallbackOutcome: Sendable, Equatable {
    case code(String)
    case error(String)
}

/// How a sign-in attempt ended; selects the page shown in the browser.
enum CallbackPage: Sendable, Equatable {
    case signedIn, denied, failed
}

/// The request line and headers of one HTTP/1.x request.
struct HTTPRequestHead: Sendable, Equatable {
    var method: String
    var target: String
    /// Names lowercased, in order (duplicates kept).
    var headers: [(name: String, value: String)]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.method == rhs.method && lhs.target == rhs.target
            && lhs.headers.map(\.name) == rhs.headers.map(\.name) && lhs.headers.map(\.value) == rhs.headers.map(\.value)
    }

    func values(_ name: String) -> [String] { headers.filter { $0.name == name }.map(\.value) }

    /// Parses everything before the first blank line; `nil` until it has arrived or when malformed.
    static func parse(_ data: Data) -> HTTPRequestHead? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)),
              let text = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8)
        else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        let requestLine = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { return nil }
        var headers: [(String, String)] = []
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return nil }
            headers.append((name, value))
        }
        return HTTPRequestHead(method: String(requestLine[0]), target: String(requestLine[1]), headers: headers)
    }
}

/// The checks of `GET /oauth/callback` for one attempt, free of sockets so tests can drive them.
/// The browser returning from Copera carries no credential: the attempt's `state`, compared in
/// constant time, is the only proof the request belongs to this sign-in.
struct CallbackRequestHandler: Sendable {
    enum Decision: Sendable, Equatable {
        /// Answer with this status and no body (or the "not found" page) and close.
        case reject(status: Int)
        /// The attempt's one callback: hand the outcome over, reply once the attempt ends.
        case accept(CallbackOutcome)
    }

    /// `127.0.0.1:<port>`: the only `Host` accepted.
    let expectedHost: String
    let state: String

    func decide(_ head: HTTPRequestHead, accepting: Bool) -> Decision {
        guard head.target.hasPrefix("/"), let url = URLComponents(string: "http://\(expectedHost)\(head.target)") else {
            return .reject(status: 400)
        }
        guard url.path == CoperaOAuth.callbackPath else { return .reject(status: 404) }
        let hosts = head.values("host")
        guard hosts.count == 1, hosts[0].lowercased() == expectedHost else { return .reject(status: 400) }
        guard head.method == "GET" else { return .reject(status: 405) }
        let items = url.queryItems ?? []
        let states = items.filter { $0.name == "state" }.compactMap(\.value)
        guard states.count == 1, Self.constantTimeEqual(states[0], state) else { return .reject(status: 400) }
        let codes = items.filter { $0.name == "code" }.map { $0.value ?? "" }
        let errors = items.filter { $0.name == "error" }.map { $0.value ?? "" }
        guard codes.count + errors.count == 1, codes.first?.isEmpty != true else { return .reject(status: 400) }
        guard accepting else { return .reject(status: 410) }
        if let code = codes.first { return .accept(.code(code)) }
        return .accept(.error(errors[0]))
    }

    static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for index in left.indices { difference |= left[index] ^ right[index] }
        return difference == 0
    }
}

/// Raw HTTP responses of the loopback listener. Pages are static (no value from the request),
/// self-contained (no remote assets) and locked down by CSP.
enum CallbackResponse {
    static func empty(status: Int, extraHeaders: [String] = []) -> Data {
        let reason = HTTPURLResponse.localizedString(forStatusCode: status).capitalized
        let lines = ["HTTP/1.1 \(status) \(reason)", "Content-Length: 0", "Cache-Control: no-store", "Connection: close"]
            + extraHeaders
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    static func page(_ page: CallbackPage, appName: String = AppBrand.displayName()) -> Data {
        let name = escapeHTML(appName)
        let (title, message) = switch page {
        case .signedIn: ("Signed in", "You are signed in to \(name). You can close this tab and return to the app.")
        case .denied: ("Sign-in cancelled", "Sign-in was cancelled. You can close this tab and try again in \(name).")
        case .failed: ("Sign-in failed", "Sign-in failed. Close this tab and try again in \(name).")
        }
        let html = """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><title>\(title) \u{2013} \(name)</title>\
        <style>body{font:16px -apple-system,system-ui,sans-serif;margin:4em auto;max-width:32em;padding:0 1em}</style>\
        </head><body><h1>\(title)</h1><p>\(message)</p></body></html>
        """
        let body = Data(html.utf8)
        let head = [
            "HTTP/1.1 200 OK",
            "Content-Type: text/html; charset=utf-8",
            "Content-Length: \(body.count)",
            "Cache-Control: no-store",
            "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'",
            "Referrer-Policy: no-referrer",
            "X-Content-Type-Options: nosniff",
            "Connection: close",
        ].joined(separator: "\r\n")
        return Data((head + "\r\n\r\n").utf8) + body
    }

    static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
