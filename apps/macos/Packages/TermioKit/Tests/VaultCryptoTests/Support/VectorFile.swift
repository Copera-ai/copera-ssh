import Foundation
import Testing
@testable import VaultCrypto

/// Builds and reads the vector files of docs/vectors/README.md.
enum VectorFile {
    /// `docs/vectors` at the repo root (this file is 6 levels below it, in Support/ one more).
    static let directory: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<8 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("docs/vectors", isDirectory: true)
    }()

    static func url(_ name: String) -> URL { directory.appendingPathComponent("\(name).json") }

    static func make(_ name: String, description: String, cases: [JSONValue]) -> JSONValue {
        .object(JSONObject([
            ("spec", .string("termio/v1")),
            ("file", .string(name)),
            ("description", .string(description)),
            ("cases", .array(cases)),
        ]))
    }

    /// One case: `op` names the operation, `output` xor `error`.
    static func positive(_ name: String, op: String, input: [(String, JSONValue)], output: [(String, JSONValue)]) -> JSONValue {
        .object(JSONObject([
            ("name", .string(name)), ("op", .string(op)),
            ("input", .object(JSONObject(input))), ("output", .object(JSONObject(output))),
        ]))
    }

    static func negative(_ name: String, op: String, input: [(String, JSONValue)], error: String) -> JSONValue {
        .object(JSONObject([
            ("name", .string(name)), ("op", .string(op)),
            ("input", .object(JSONObject(input))), ("error", .string(error)),
        ]))
    }

    /// `TERMIO_WRITE_VECTORS=1`: every file is regenerated exactly once, before the first test
    /// reads or compares one (a `static let` initializer runs once, thread-safely), so a single
    /// `swift test` run both writes and verifies.
    static let writing = ProcessInfo.processInfo.environment["TERMIO_WRITE_VECTORS"] == "1"

    static let prepared: Result<Void, any Error> = Result {
        guard writing else { return }
        for (name, build) in VectorGenerator.files {
            try build().prettyEncoded().write(to: url(name), options: .atomic)
        }
    }

    static func load(_ name: String) throws -> [VectorCase] {
        try prepared.get()
        let data = try Data(contentsOf: url(name))
        let root = try #require(try JSONValue.parse(data).objectValue)
        #expect(root["spec"]?.stringValue == "termio/v1")
        #expect(root["file"]?.stringValue == name)
        let cases = try #require(root["cases"]?.arrayValue)
        return try cases.map { try VectorCase(#require($0.objectValue)) }
    }
}

/// UTF-8 text of generated JSON (always valid UTF-8).
func utf8(_ data: Data) -> String { String(bytes: data, encoding: .utf8) ?? "" }

func hex(_ data: Data) -> JSONValue { .string(data.hexString) }
func text(_ value: String) -> JSONValue { .string(value) }
func number(_ value: Int) -> JSONValue { .int(value) }

/// A parsed vector case with typed field access.
struct VectorCase: CustomStringConvertible {
    let name: String
    let op: String
    let input: JSONObject
    let output: JSONObject?
    let error: String?

    init(_ object: JSONObject) throws {
        name = try #require(object["name"]?.stringValue)
        op = try #require(object["op"]?.stringValue)
        input = try #require(object["input"]?.objectValue)
        output = object["output"]?.objectValue
        error = object["error"]?.stringValue
        #expect((output == nil) != (error == nil), "case \(name) needs exactly one of output/error")
    }

    var description: String { name }

    func data(_ key: String) throws -> Data { try Self.data(input, key, name) }
    func string(_ key: String) throws -> String { try #require(input[key]?.stringValue, "\(name): input.\(key)") }
    func int(_ key: String) throws -> Int { try #require(input[key]?.intValue, "\(name): input.\(key)") }
    func oid(_ key: String) throws -> ObjectId { try ObjectId(string(key)) }
    func itemId(_ key: String) throws -> ItemId { try ItemId(string(key)) }

    func out(_ key: String) throws -> Data { try Self.data(#require(output, "\(name) has no output"), key, name) }
    func outString(_ key: String) throws -> String { try #require(output?[key]?.stringValue, "\(name): output.\(key)") }

    static func data(_ object: JSONObject, _ key: String, _ name: String) throws -> Data {
        let value = try #require(object[key]?.stringValue, "\(name): \(key)")
        return try #require(Data(hex: value), "\(name): \(key) is not hex")
    }

    /// Runs `body` and checks it matches the case: no throw for positive cases, the spec error
    /// code for negative ones.
    func run(sourceLocation: SourceLocation = #_sourceLocation, _ body: () throws -> Void) {
        if let error {
            expectCryptoError(error, "\(name)", sourceLocation: sourceLocation, body)
        } else {
            do { try body() } catch { Issue.record("\(name): \(error)", sourceLocation: sourceLocation) }
        }
    }
}
