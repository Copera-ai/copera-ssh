import Foundation
import SFTPKit
import Testing

@Suite struct SFTPFormatTests {
    private func file(_ name: String, size: UInt64 = 0, mode: UInt32 = 0o100644) -> FileEntry {
        FileEntry(name: name, path: "/tmp/\(name)", kind: .file, size: size, mode: mode)
    }

    @Test func bytes() {
        #expect(SFTPFormat.bytes(0) == "0 bytes")
        #expect(SFTPFormat.bytes(1) == "1 byte")
        #expect(SFTPFormat.bytes(999) == "999 bytes")
        #expect(SFTPFormat.bytes(1000) == "1.0 KB")
        #expect(SFTPFormat.bytes(9370) == "9.4 KB")
        #expect(SFTPFormat.bytes(150_000) == "150 KB")
        #expect(SFTPFormat.bytes(999_990) == "1.0 MB")
        #expect(SFTPFormat.bytes(1_000_000) == "1.0 MB")
        #expect(SFTPFormat.bytes(2_500_000_000) == "2.5 GB")
    }

    @Test func sizeColumn() {
        let folder = FileEntry(name: "src", path: "/src", kind: .directory, size: 4096, mode: 0o040755)
        let link = FileEntry(name: "l", path: "/l", kind: .symlink, size: 9, mode: 0o120777, symlinkTarget: "src", targetIsDirectory: true)
        #expect(SFTPFormat.size(folder) == "--")
        #expect(SFTPFormat.size(link) == "--")
        #expect(SFTPFormat.size(file("a", size: 21)) == "21 bytes")
    }

    @Test func kinds() {
        #expect(SFTPFormat.kind(file("notes.txt")) == "TXT file")
        #expect(SFTPFormat.kind(file("Makefile")) == "File")
        #expect(SFTPFormat.kind(file(".profile")) == "File")
        #expect(SFTPFormat.kind(file("archive.tar.gz")) == "GZ file")
        #expect(SFTPFormat.kind(FileEntry(name: "d", path: "/d", kind: .directory)) == "Folder")
        #expect(SFTPFormat.kind(FileEntry(name: "l", path: "/l", kind: .symlink, targetIsDirectory: true)) == "Link to folder")
        #expect(SFTPFormat.kind(FileEntry(name: "l", path: "/l", kind: .symlink)) == "Link")
        #expect(SFTPFormat.kind(FileEntry(name: "p", path: "/p", kind: .other)) == "Special")
    }

    @Test func permissionsLine() {
        #expect(SFTPFormat.permissionsLine(file("a", mode: 0o100644)) == "-rw-r--r--")
        let link = FileEntry(name: "l", path: "/l", kind: .symlink, mode: 0o120777, symlinkTarget: "/etc/hosts")
        #expect(SFTPFormat.permissionsLine(link) == "lrwxrwxrwx \u{2192} /etc/hosts")
    }

    @Test func dates() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let date = Date(timeIntervalSince1970: 1_797_000_000)
        let text = SFTPFormat.date(date, locale: Locale(identifier: "en_US"), timeZone: utc)
        #expect(text.contains("2026"))
        #expect(SFTPFormat.date(nil) == "--")
    }

    @Test func rateAndETA() {
        #expect(SFTPFormat.rate(0) == "")
        #expect(SFTPFormat.rate(123_000_000) == "123 MB/s")
        #expect(SFTPFormat.rate(2_340_000) == "2.3 MB/s")
        #expect(SFTPFormat.eta(nil) == nil)
        #expect(SFTPFormat.eta(7.2) == "8s left")
        #expect(SFTPFormat.eta(185) == "3m 05s left")
        #expect(SFTPFormat.eta(3720) == "1h 02m left")
        #expect(SFTPFormat.amount(done: 1_200_000, total: 4_000_000) == "1.2 MB of 4.0 MB")
        #expect(SFTPFormat.amount(done: 500, total: 0) == "500 bytes")
    }

    @Test func transferStatus() {
        var progress = SFTPTransferRow(name: "big.iso", direction: .upload, destinationPath: "/srv/big.iso")
        #expect(SFTPFormat.status(progress) == "Waiting")
        progress.state = .running
        progress.bytesDone = 1_000_000
        progress.bytesTotal = 4_000_000
        progress.bytesPerSecond = 1_000_000
        progress.estimatedTimeRemaining = 3
        #expect(SFTPFormat.status(progress) == "1.0 MB of 4.0 MB \u{00B7} 1.0 MB/s \u{00B7} 3s left")
        progress.state = .completed
        #expect(SFTPFormat.status(progress) == "Done \u{2014} 4.0 MB")
        progress.skippedSymlinks = 2
        #expect(SFTPFormat.status(progress) == "Done \u{2014} 4.0 MB \u{00B7} 2 symlinks skipped")
        progress.skippedSymlinks = 0
        progress.skippedOthers = 1
        #expect(SFTPFormat.status(progress) == "Done \u{2014} 4.0 MB \u{00B7} 1 other item skipped")
        progress.skippedOthers = 0
        progress.renamed = 2
        #expect(SFTPFormat.status(progress) == "Done \u{2014} 4.0 MB \u{00B7} 2 renamed")
        progress.renamed = 0
        progress.state = .failed("Permission denied: x")
        #expect(SFTPFormat.status(progress).hasPrefix("Permission denied"))
        #expect(progress.state.isFinished)
        progress.state = .running
        progress.filesTotal = 3
        progress.filesDone = 1
        #expect(SFTPFormat.status(progress).contains("1 of 3 files"))
    }
}
