import Foundation

/// A JSON value kept verbatim. Every model carries the fields it does not understand in an
/// `extras` map of these, so a newer client's data survives an edit on this one
/// (`docs/E2E.md` §8.2: unknown fields MUST be preserved).
public enum JSONValue: Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    /// A number that a `Double` would change, as written (RFC 8259). Made by ``number(lexeme:)`` only,
    /// so equal small numbers are always ``number(_:)``.
    case exactNumber(String)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public var stringValue: String? {
        if case let .string(value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        if case let .number(value) = self, value.rounded() == value, abs(value) < 1e15 { return Int(value) }
        return nil
    }

    /// The number a JSON lexeme stands for, digit for digit (`docs/E2E-vaults.md` §8.2).
    public static func number(lexeme: String) -> JSONValue {
        guard let value = Double(lexeme), value.isFinite, let exact = DecimalNumber(lexeme),
              exact == DecimalNumber(lexemeOf(value)) else { return .exactNumber(lexeme) }
        return .number(value)
    }

    /// The JSON lexeme of a number; nil for any other value.
    public var numberLexeme: String? {
        switch self {
        case let .number(value): Self.lexemeOf(value)
        case let .exactNumber(lexeme): lexeme
        default: nil
        }
    }

    private static func lexemeOf(_ value: Double) -> String {
        JSONValue.number(value).intValue.map { String($0) } ?? value.description
    }

    public var boolValue: Bool? {
        if case let .bool(value) = self { return value }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case let .array(value) = self { return value }
        return nil
    }
}

extension JSONValue: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .number(lexeme: String(value))
        } else if let value = try? container.decode(UInt64.self) {
            self = .number(lexeme: String(value))
        } else if let value = try? container.decode(Decimal.self) {
            // Exact up to the 38 digits of `Decimal`; items go through the lexemes instead.
            self = .number(lexeme: value.description)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .number(value):
            if let int = intValue { try container.encode(int) } else { try container.encode(value) }
        case let .exactNumber(lexeme):
            if let int = Int64(lexeme) {
                try container.encode(int)
            } else if let int = UInt64(lexeme) {
                try container.encode(int)
            } else if let decimal = Decimal(string: lexeme, locale: Locale(identifier: "en_US_POSIX")) {
                try container.encode(decimal)
            } else {
                try container.encode(Double(lexeme))
            }
        case let .string(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }
}

/// A decimal number in one form only: digits without outer zeros, and a power of ten.
private struct DecimalNumber: Equatable {
    var isNegative: Bool
    var digits: String
    var exponent: Int

    /// nil when it is not a number, or its exponent is out of any useful range.
    init?(_ lexeme: String) {
        let parts = lexeme.split(maxSplits: 1, omittingEmptySubsequences: false) { $0 == "e" || $0 == "E" }
        guard let mantissa = parts.first, let power = parts.count > 1 ? Int(parts[1]) : 0, (-100_000...100_000).contains(power) else { return nil }
        let unsigned = mantissa.hasPrefix("-") ? mantissa.dropFirst() : mantissa
        let halves = unsigned.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let fraction = halves.count > 1 ? halves[1] : ""
        var all = Substring(halves[0] + fraction).drop { $0 == "0" }
        guard all.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        exponent = power - fraction.count
        while all.last == "0" {
            all.removeLast()
            exponent += 1
        }
        digits = String(all)
        isNegative = !all.isEmpty && mantissa.hasPrefix("-")
        if all.isEmpty { exponent = 0 }
    }
}
