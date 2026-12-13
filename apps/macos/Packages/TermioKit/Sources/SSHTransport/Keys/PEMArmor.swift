import Foundation

/// RFC 7468 text armor (`-----BEGIN <label>-----`), plus RFC 1421 headers (`Proc-Type`, `DEK-Info`)
/// used by legacy encrypted OpenSSL keys.
struct PEMArmor {
    let label: String
    let headers: [String: String]
    let body: [UInt8]

    /// Every armored block in `text`, in order (e.g. OpenSSL writes `EC PARAMETERS` before `EC PRIVATE KEY`).
    static func blocks(_ text: String) throws -> [PEMArmor] {
        let lines = text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var result: [PEMArmor] = []
        var cursor = 0
        while let start = lines[cursor...].firstIndex(where: { $0.hasPrefix("-----BEGIN ") && $0.hasSuffix("-----") }) {
            let label = String(lines[start].dropFirst("-----BEGIN ".count).dropLast(5))
            let endLine = "-----END \(label)-----"
            guard let end = lines[(start + 1)...].firstIndex(of: endLine) else {
                throw SSHKeyError.invalidFormat("missing \(endLine) line")
            }
            result.append(try block(label: label, lines: Array(lines[(start + 1) ..< end])))
            cursor = end + 1
        }
        return result
    }

    private static func block(label: String, lines: [String]) throws -> PEMArmor {
        var headers: [String: String] = [:]
        var bodyLines = lines
        // RFC 1421 header block: `Name: value` lines (base64 never contains ':'), then an empty line.
        while let first = bodyLines.first, let colon = first.firstIndex(of: ":") {
            headers[String(first[..<colon])] = first[first.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            bodyLines.removeFirst()
        }
        let base64 = bodyLines.joined().filter { !$0.isWhitespace }
        guard !base64.isEmpty, let data = Data(base64Encoded: base64) else {
            throw SSHKeyError.invalidFormat("bad base64 in \(label) block")
        }
        return PEMArmor(label: label, headers: headers, body: [UInt8](data))
    }

    /// Armors `body` with 64-character lines (or `lineLength`), trailing newline included.
    static func encode(label: String, body: [UInt8], lineLength: Int = 64) -> String {
        let base64 = Data(body).base64EncodedString()
        var output = "-----BEGIN \(label)-----\n"
        var index = base64.startIndex
        while index < base64.endIndex {
            let next = base64.index(index, offsetBy: lineLength, limitedBy: base64.endIndex) ?? base64.endIndex
            output += base64[index ..< next] + "\n"
            index = next
        }
        return output + "-----END \(label)-----\n"
    }
}
