import Foundation

/// When two names are one file where a folder is copied to.
enum NameRule {
    /// Linux: every byte counts.
    case exact
    /// A Mac's case-sensitive disk: only how an accent is written does not count.
    case sensitive
    /// A Mac's usual disk, and Windows: neither does upper or lower case.
    case insensitive

    /// Equal for names that are one.
    func key(_ name: String) -> [UInt8] {
        switch self {
        case .exact: Array(name.utf8)
        case .sensitive: Array(name.decomposedStringWithCanonicalMapping.utf8)
        // Through upper case, so that letters with two small forms count as one.
        case .insensitive: Array(name.uppercased().lowercased().decomposedStringWithCanonicalMapping.utf8)
        }
    }

    /// The names of one folder as they can be side by side: a later one that would be the same file as
    /// one before it gets a number. `rule` is only asked when that could be.
    static func distinct(_ names: [String], rule: @Sendable () async throws -> NameRule) async throws -> [String] {
        // Names that differ for this one differ for all.
        guard Set(names.map(insensitive.key)).count < names.count else { return names }
        let rule = try await rule()
        let all = Set(names.map(rule.key))
        var taken: Set<[UInt8]> = []
        var result: [String] = []
        for name in names {
            if taken.insert(rule.key(name)).inserted {
                result.append(name)
            } else {
                let unique = await RemotePath.uniqueName(name) { all.contains(rule.key($0)) || taken.contains(rule.key($0)) }
                taken.insert(rule.key(unique))
                result.append(unique)
            }
        }
        return result
    }
}

extension TransferEndpoints {
    /// `directory`: one that exists at the destination.
    func nameRule(in directory: String) async throws -> NameRule {
        switch destination {
        case .local:
            let values = try? URL(fileURLWithPath: directory).resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            return values?.volumeSupportsCaseSensitiveNames == true ? .sensitive : .insensitive
        case let .remote(client):
            if try await client.isWindowsServer(directory) { return .insensitive }
            // SFTP does not say: the folder is also there in the other case, or not.
            let swapped = String(directory.map { Character($0.isUppercase ? $0.lowercased() : $0.uppercased()) })
            guard swapped != directory else { return .exact }
            do {
                return try await client.lstatIfExists(swapped) == nil ? .exact : .insensitive
            } catch let error as SFTPError where !error.isConnectionLoss {
                return .exact
            }
        }
    }
}
