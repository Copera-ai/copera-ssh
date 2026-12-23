import Foundation

/// A JSON value that keeps object key order and number lexemes, so items re-encode with every
/// unknown field intact (docs/E2E.md §8.2).
public indirect enum JSONValue: Sendable, Equatable {
    case null
    case bool(Bool)
    /// The number as written (RFC 8259 grammar), so unknown numbers survive a round trip.
    case number(String)
    case string(String)
    case array([JSONValue])
    case object(JSONObject)

    public static func int(_ value: Int) -> JSONValue { .number(String(value)) }

    public var stringValue: String? {
        if case let .string(value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case let .bool(value) = self { return value }
        return nil
    }

    /// The value as an `Int` when it is a JSON integer (no fraction or exponent) in range.
    public var intValue: Int? {
        guard case let .number(lexeme) = self, !lexeme.contains(where: { ".eE".contains($0) }) else { return nil }
        return Int(lexeme)
    }

    public var arrayValue: [JSONValue]? {
        if case let .array(value) = self { return value }
        return nil
    }

    public var objectValue: JSONObject? {
        if case let .object(value) = self { return value }
        return nil
    }
}

/// A JSON object with insertion-ordered keys. Duplicate keys are rejected when parsing. Keys are the
/// same only when their code points are (RFC 8259 §8.3), unlike Swift strings.
public struct JSONObject: Sendable, Equatable, Sequence {
    public private(set) var entries: [(key: String, value: JSONValue)] = []

    public init() {}

    public init(_ entries: [(String, JSONValue)]) {
        for (key, value) in entries { self[key] = value }
    }

    public var keys: [String] { entries.map(\.key) }
    public var count: Int { entries.count }

    /// Get: the stored value (including `.null`). Set: replaces in place, appends a new key at
    /// the end, or removes the key when `nil`.
    public subscript(key: String) -> JSONValue? {
        get { entries.first { Self.isSame($0.key, key) }?.value }
        set {
            let index = entries.firstIndex { Self.isSame($0.key, key) }
            switch (index, newValue) {
            case let (index?, value?): entries[index].value = value
            case let (index?, nil): entries.remove(at: index)
            case let (nil, value?): entries.append((key, value))
            case (nil, nil): break
            }
        }
    }

    /// The value with `null` read as absent (§8.2).
    public func present(_ key: String) -> JSONValue? {
        guard let value = self[key], value != .null else { return nil }
        return value
    }

    public func makeIterator() -> IndexingIterator<[(key: String, value: JSONValue)]> {
        entries.makeIterator()
    }

    public static func == (lhs: JSONObject, rhs: JSONObject) -> Bool {
        lhs.entries.count == rhs.entries.count && zip(lhs.entries, rhs.entries).allSatisfy { isSame($0.key, $1.key) && $0.value == $1.value }
    }

    private static func isSame(_ one: String, _ other: String) -> Bool { one.utf8.elementsEqual(other.utf8) }
}

// MARK: - Encoding

public extension JSONValue {
    /// Compact UTF-8 JSON (no whitespace). Strings escape `"`, `\` and control characters only;
    /// non-ASCII is written as UTF-8.
    func encoded() -> Data {
        var out = ""
        write(to: &out, indent: nil, level: 0)
        return Data(out.utf8)
    }

    /// 2-space indented JSON with a trailing newline (vector files).
    func prettyEncoded() -> Data {
        var out = ""
        write(to: &out, indent: "  ", level: 0)
        out.append("\n")
        return Data(out.utf8)
    }

    private func write(to out: inout String, indent: String?, level: Int) {
        switch self {
        case .null: out.append("null")
        case let .bool(value): out.append(value ? "true" : "false")
        case let .number(lexeme): out.append(lexeme)
        case let .string(value): Self.writeString(value, to: &out)
        case let .array(values):
            writeContainer(open: "[", close: "]", count: values.count, out: &out, indent: indent, level: level) { index, out in
                values[index].write(to: &out, indent: indent, level: level + 1)
            }
        case let .object(object):
            writeContainer(open: "{", close: "}", count: object.count, out: &out, indent: indent, level: level) { index, out in
                let entry = object.entries[index]
                Self.writeString(entry.key, to: &out)
                out.append(indent == nil ? ":" : ": ")
                entry.value.write(to: &out, indent: indent, level: level + 1)
            }
        }
    }

    // swiftlint:disable:next function_parameter_count
    private func writeContainer(
        open: String, close: String, count: Int, out: inout String, indent: String?, level: Int,
        element: (Int, inout String) -> Void
    ) {
        out.append(open)
        guard count > 0 else { return out.append(close) }
        for index in 0..<count {
            if index > 0 { out.append(",") }
            if let indent { out.append("\n" + String(repeating: indent, count: level + 1)) }
            element(index, &out)
        }
        if let indent { out.append("\n" + String(repeating: indent, count: level)) }
        out.append(close)
    }

    private static func writeString(_ value: String, to out: inout String) {
        out.append("\"")
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out.append("\\\"")
            case "\\": out.append("\\\\")
            case "\n": out.append("\\n")
            case "\r": out.append("\\r")
            case "\t": out.append("\\t")
            case "\u{08}": out.append("\\b")
            case "\u{0C}": out.append("\\f")
            case _ where scalar.value < 0x20:
                let hex = String(scalar.value, radix: 16)
                out.append("\\u" + String(repeating: "0", count: 4 - hex.count) + hex)
            default: out.unicodeScalars.append(scalar)
            }
        }
        out.append("\"")
    }
}
