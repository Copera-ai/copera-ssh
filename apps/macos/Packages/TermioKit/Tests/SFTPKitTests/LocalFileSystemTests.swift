import Darwin
import Foundation
@testable import SFTPKit
import Testing

struct LocalFileSystemTests {
    /// A fresh temp dir used as the file system's home; removed by the caller.
    func makeSandbox() throws -> (LocalFileSystem, String) {
        let base = RemotePath.normalize(FileManager.default.temporaryDirectory.path)
        let dir = RemotePath.join(base, "sftpkit-local-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: false)
        return (LocalFileSystem(home: dir), dir)
    }

    @Test func listsKindsHiddenAndSymlinks() async throws {
        let (fs, dir) = try makeSandbox()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try Data("hello".utf8).write(to: URL(fileURLWithPath: dir + "/file.txt"))
        try Data().write(to: URL(fileURLWithPath: dir + "/.hidden"))
        try FileManager.default.createDirectory(atPath: dir + "/sub", withIntermediateDirectories: false)
        #expect(symlink("sub", dir + "/link-to-dir") == 0)
        #expect(symlink("file.txt", dir + "/link-to-file") == 0)
        #expect(chmod(dir + "/file.txt", 0o640) == 0)

        let entries = try await fs.list(dir)
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
        #expect(Set(byName.keys) == ["file.txt", ".hidden", "sub", "link-to-dir", "link-to-file"])
        let file = try #require(byName["file.txt"])
        #expect(file.kind == .file && file.size == 5 && file.path == dir + "/file.txt")
        #expect(file.permissionsString == "-rw-r-----")
        #expect(file.modified != nil && file.uid == getuid())
        #expect(byName[".hidden"]?.isHidden == true)
        #expect(byName["sub"]?.kind == .directory && byName["sub"]?.isNavigable == true)
        let linkDir = try #require(byName["link-to-dir"])
        #expect(linkDir.kind == .symlink && linkDir.symlinkTarget == "sub" && linkDir.targetIsDirectory && linkDir.isNavigable)
        let linkFile = try #require(byName["link-to-file"])
        #expect(linkFile.kind == .symlink && !linkFile.targetIsDirectory && linkFile.permissionsString.hasPrefix("l"))
        #expect(try await fs.entry(at: dir + "/sub").kind == .directory)
    }

    @Test func canonicalize() async throws {
        let fs = LocalFileSystem(home: "/Users/test")
        #expect(try await fs.homeDirectory() == "/Users/test")
        #expect(try await fs.canonicalize("~") == "/Users/test")
        #expect(try await fs.canonicalize("") == "/Users/test")
        #expect(try await fs.canonicalize("~/a/../b") == "/Users/test/b")
        #expect(try await fs.canonicalize("docs/") == "/Users/test/docs")
        #expect(try await fs.canonicalize("/tmp/./x/..") == "/tmp")
        #expect(!fs.isRemote)
    }

    @Test func mutations() async throws {
        let (fs, dir) = try makeSandbox()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try await fs.makeDirectory(dir + "/tree")
        try await fs.makeDirectory(dir + "/tree/deep")
        try Data("x".utf8).write(to: URL(fileURLWithPath: dir + "/tree/deep/f"))
        try Data("y".utf8).write(to: URL(fileURLWithPath: dir + "/outside"))
        #expect(symlink(dir + "/outside", dir + "/tree/link") == 0)
        await #expect(throws: SFTPError.self) { try await fs.makeDirectory(dir + "/tree") }

        try await fs.setPermissions(dir + "/outside", mode: 0o600)
        #expect(try await fs.entry(at: dir + "/outside").permissions == 0o600)

        try await fs.rename(dir + "/tree", to: dir + "/moved")
        #expect(FileManager.default.fileExists(atPath: dir + "/moved/deep/f"))
        await #expect(throws: SFTPError.failure("outside already exists")) {
            try await fs.rename(dir + "/moved", to: dir + "/outside")
        }

        let moved = try await fs.entry(at: dir + "/moved")
        try await fs.remove(moved)
        #expect(!FileManager.default.fileExists(atPath: dir + "/moved"))
        // The symlink inside was removed, not followed.
        #expect(FileManager.default.fileExists(atPath: dir + "/outside"))

        await #expect(throws: SFTPError.noSuchFile("opendir \(dir)/missing")) { try await fs.list(dir + "/missing") }
    }
}
