import Darwin
import Foundation

/// Wire format: one JSON object per line (UTF-8, `\n` terminated), one request and one
/// response per connection. The helper connects, sends `AskpassRequest`, reads `AskpassResponse`.
public struct AskpassRequest: Codable, Sendable {
    public var v: Int = 1
    /// One-time token from `TERMIO_ASKPASS_TOKEN`; identifies the session too.
    public var token: String
    /// argv[1] exactly as ssh passed it.
    public var prompt: String
    /// `SSH_ASKPASS_PROMPT`: "confirm", "none" or nil (secret entry).
    public var hint: String?
    /// The ssh (or ssh-add) process that ran the helper.
    public var parentPID: Int32
    /// Set instead of a prompt when ssh's LocalCommand runs `termio-askpass --event <name>`
    /// (e.g. "authenticated"). The response is ignored.
    public var event: String?

    public init(token: String, prompt: String, hint: String?, parentPID: Int32, event: String? = nil) {
        self.token = token
        self.prompt = prompt
        self.hint = hint
        self.parentPID = parentPID
        self.event = event
    }
}

public struct AskpassResponse: Codable, Sendable {
    /// nil = cancel (helper exits 1, ssh treats it as "no answer").
    public var reply: String?

    public init(reply: String?) { self.reply = reply }
}

public enum Socket {
    public static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return addr
    }

    public static func readLine(_ fd: Int32, limit: Int = 64 * 1024) -> Data? {
        var data = Data()
        var byte: UInt8 = 0
        while data.count < limit {
            let n = read(fd, &byte, 1)
            if n <= 0 { return data.isEmpty ? nil : data }
            if byte == UInt8(ascii: "\n") { return data }
            data.append(byte)
        }
        return nil
    }

    public static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = write(fd, raw.baseAddress! + off, raw.count - off)
                if n <= 0 { return false }
                off += n
            }
            return true
        }
    }
}
