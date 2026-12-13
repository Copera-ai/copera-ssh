@testable import SFTPKit
import Testing

struct RemotePathTests {
    @Test func normalize() {
        #expect(RemotePath.normalize("/a//b/./c/../d/") == "/a/b/d")
        #expect(RemotePath.normalize("/../..") == "/")
        #expect(RemotePath.normalize("/") == "/")
        #expect(RemotePath.normalize("a/../..") == "..")
        #expect(RemotePath.normalize("./") == ".")
        #expect(RemotePath.normalize("a/./b") == "a/b")
    }

    @Test func parentAndLastComponent() {
        #expect(RemotePath.parent("/a/b/c") == "/a/b")
        #expect(RemotePath.parent("/a") == "/")
        #expect(RemotePath.parent("/") == "/")
        #expect(RemotePath.parent("/a/b/") == "/a")
        #expect(RemotePath.lastComponent("/a/b.txt") == "b.txt")
        #expect(RemotePath.lastComponent("/a/b/") == "b")
        #expect(RemotePath.lastComponent("/") == "/")
        #expect(RemotePath.lastComponent("name") == "name")
        #expect(RemotePath.join("/", "x") == "/x")
        #expect(RemotePath.join("/a", "x") == "/a/x")
    }

    @Test func components() {
        let parts = RemotePath.components("/var//log/../tmp")
        #expect(parts.map(\.name) == ["/", "var", "tmp"])
        #expect(parts.map(\.path) == ["/", "/var", "/var/tmp"])
        #expect(RemotePath.components("/").map(\.path) == ["/"])
    }

    @Test func uniqueName() async {
        let taken: Set = ["a.txt", "a 2.txt", "dir", "dir 2", "dir 3", ".bashrc"]
        let exists: (String) async -> Bool = { taken.contains($0) }
        #expect(await RemotePath.uniqueName("a.txt", exists: exists) == "a 3.txt")
        #expect(await RemotePath.uniqueName("dir", exists: exists) == "dir 4")
        #expect(await RemotePath.uniqueName(".bashrc", exists: exists) == ".bashrc 2")
        #expect(await RemotePath.uniqueName("archive.tar.gz", exists: exists) == "archive.tar 2.gz")
    }
}
