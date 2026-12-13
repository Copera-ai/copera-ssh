import Foundation

/// One dispatched Server-Sent Event (`text/event-stream`).
public struct ServerSentEvent: Sendable, Hashable {
    /// The `event:` field, `"message"` when the event did not set one.
    public var event: String
    /// The `data:` lines joined with `\n`.
    public var data: String
    /// The last event id seen on the stream (`id:` persists across events).
    public var id: String?

    public init(event: String = "message", data: String, id: String? = nil) {
        self.event = event
        self.data = data
        self.id = id
    }
}

/// Incremental `text/event-stream` parser following the WHATWG rules.
///
/// Fed byte by byte (not line by line: `AsyncBytes.lines` drops the blank lines
/// that dispatch events). Lines end with `\n`, `\r\n` or `\r`; lines starting
/// with `:` are comments (`: ping`); `field: value` strips one leading space
/// from the value; `data` lines are joined with `\n`; a blank line dispatches
/// the event unless no `data` field was seen; `retry` (ASCII digits only) sets
/// ``retryMilliseconds``; unknown fields are ignored. Bytes are decoded as
/// UTF-8 (invalid sequences become U+FFFD) and a leading byte-order mark is skipped.
public struct ServerSentEventParser: Sendable {
    private static let lf: UInt8 = 0x0A
    private static let cr: UInt8 = 0x0D
    private static let colon: UInt8 = 0x3A
    private static let space: UInt8 = 0x20
    private static let bom: [UInt8] = [0xEF, 0xBB, 0xBF]

    private var line: [UInt8] = []
    private var afterCR = false
    private var atStreamStart = true
    private var eventType = ""
    private var data = ""
    private var hasData = false
    private var lastEventID: String?

    /// The server's reconnection delay (`retry:` field), when it sent one.
    public private(set) var retryMilliseconds: Int?

    public init() {}

    /// Feeds one byte; returns the event a blank line just dispatched, if any.
    public mutating func consume(_ byte: UInt8) -> ServerSentEvent? {
        if afterCR {
            afterCR = false
            if byte == Self.lf { return nil } // second half of a CRLF
        }
        switch byte {
        case Self.cr:
            afterCR = true
            return endLine()
        case Self.lf:
            return endLine()
        default:
            line.append(byte)
            if atStreamStart, line.count <= Self.bom.count {
                if line == Self.bom {
                    line.removeAll(keepingCapacity: true)
                    atStreamStart = false
                } else if !Self.bom.starts(with: line) {
                    atStreamStart = false
                }
            }
            return nil
        }
    }

    /// Feeds a chunk of bytes; returns the events it completed, in order.
    public mutating func consume(_ bytes: some Sequence<UInt8>) -> [ServerSentEvent] {
        var events: [ServerSentEvent] = []
        for byte in bytes {
            if let event = consume(byte) { events.append(event) }
        }
        return events
    }

    private mutating func endLine() -> ServerSentEvent? {
        atStreamStart = false
        defer { line.removeAll(keepingCapacity: true) }
        if line.isEmpty { return dispatch() }
        if line.first == Self.colon { return nil }

        let field: [UInt8]
        var value: ArraySlice<UInt8>
        if let colon = line.firstIndex(of: Self.colon) {
            field = Array(line[..<colon])
            value = line[(colon + 1)...]
            if value.first == Self.space { value = value.dropFirst() }
        } else {
            field = line
            value = []
        }
        // Lossy decoding (U+FFFD for invalid bytes) is what the SSE spec mandates.
        // swiftlint:disable:next optional_data_string_conversion
        process(field: String(decoding: field, as: UTF8.self), value: String(decoding: value, as: UTF8.self))
        return nil
    }

    private mutating func process(field: String, value: String) {
        switch field {
        case "event":
            eventType = value
        case "data":
            if hasData { data.append("\n") }
            data.append(value)
            hasData = true
        case "id":
            if !value.contains("\u{0}") { lastEventID = value }
        case "retry":
            if !value.isEmpty, value.utf8.allSatisfy({ (0x30...0x39).contains($0) }), let ms = Int(value) {
                retryMilliseconds = ms
            }
        default:
            break
        }
    }

    private mutating func dispatch() -> ServerSentEvent? {
        defer {
            eventType = ""
            data = ""
            hasData = false
        }
        guard hasData else { return nil }
        return ServerSentEvent(event: eventType.isEmpty ? "message" : eventType, data: data, id: lastEventID)
    }
}
