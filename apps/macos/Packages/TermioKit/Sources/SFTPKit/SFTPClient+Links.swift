import Foundation

/// Links that a server does not show as such. Taken for folders, they would lead a copy or a deletion
/// somewhere else.
extension SFTPClient {
    /// Paths on Windows start with a drive: `/C:/Users`.
    func isWindowsServer(_ path: String) async throws -> Bool {
        if Self.hasDrive(path) { return true }
        if let startsInDrive { return startsInDrive }
        let answer = Self.hasDrive(try await realpath("."))
        startsInDrive = answer
        return answer
    }

    private static func hasDrive(_ path: String) -> Bool { path.dropFirst(2).first == ":" }

    /// OpenSSH for Windows lists a junction as a folder. Asked where one leads, it calls that a bad
    /// message, while a folder is a plain failure. A newer server may give an answer. One that says the
    /// same of every folder tells nothing.
    func isJunction(_ path: String) async throws -> Bool {
        guard try await isWindowsServer(path) else { return false }
        let answer = try await readlinkStatus(path)
        guard answer == 0 || answer == 5 else { return false }
        if let answerForFolder { return answer != answerForFolder }
        // The top of a drive is no junction.
        let folder = try await readlinkStatus(Self.hasDrive(path) ? path.prefix(3) + "/" : "/")
        answerForFolder = folder
        return answer != folder
    }

    /// 0 when it said where the link leads.
    private func readlinkStatus(_ path: String) async throws -> UInt32 {
        let packet = try await send(pathRequest(FXP.readlink, path))
        guard packet.type == FXP.status else { return 0 }
        var reader = ByteReader(packet.payload, at: 4)
        return try reader.u32()
    }

    /// A junction becomes the link it is.
    func unmasked(_ attributes: SFTPAttributes, at path: String) async throws -> SFTPAttributes {
        guard attributes.isDirectory, try await isJunction(path) else { return attributes }
        var link = attributes
        link.permissions = (attributes.permissions ?? 0) & ~FileMode.typeMask | FileMode.symlink
        return link
    }

    /// ``listEntries(_:)`` with every link shown as one.
    nonisolated func listUnmasked(_ path: String) async throws -> [SFTPNameEntry] {
        let entries = try await listEntries(path)
        guard try await isWindowsServer(path) else { return entries }
        return try await concurrently(entries) { entry in
            var entry = entry
            entry.attributes = try await self.unmasked(entry.attributes, at: RemotePath.join(path, entry.name))
            return entry
        }
    }
}
