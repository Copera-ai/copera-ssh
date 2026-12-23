import Foundation
import SFTPKit

/// Text shown in the SFTP panes and the transfer list (our own wording and formats).
enum SFTPFormat {
    /// Size column: `--` for folders, else a human readable size.
    static func size(_ entry: FileEntry) -> String {
        entry.isNavigable || entry.kind == .directory ? "--" : bytes(entry.size)
    }

    /// `0 bytes`, `1 byte`, `999 bytes`, `9.4 KB`, `150 KB`, `1.0 MB`, `2.5 GB` (decimal units, like Finder).
    static func bytes(_ count: UInt64) -> String {
        if count == 1 { return "1 byte" }
        if count < 1000 { return "\(count) bytes" }
        let units = ["KB", "MB", "GB", "TB", "PB"]
        var value = Double(count) / 1000
        var index = 0
        while value >= 999.95, index < units.count - 1 {
            value /= 1000
            index += 1
        }
        let text = value < 99.95 ? String(format: "%.1f", value) : String(format: "%.0f", value)
        return "\(text) \(units[index])"
    }

    /// Date Modified column: medium date + short time in the given locale and zone; `--` when unknown.
    static func date(_ date: Date?, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        guard let date else { return "--" }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// Kind column: `Folder`, `Link to folder`, `Link`, `JSON file`, `File`, `Special`.
    static func kind(_ entry: FileEntry) -> String {
        switch entry.kind {
        case .directory: return "Folder"
        case .symlink: return entry.targetIsDirectory ? "Link to folder" : "Link"
        case .other: return "Special"
        case .file:
            let ext = fileExtension(entry.name)
            return ext.isEmpty ? "File" : "\(ext.uppercased()) file"
        }
    }

    /// The extension after the last dot; empty for dot files (`.bashrc`) and names without one.
    static func fileExtension(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[name.index(after: dot)...])
    }

    /// The line under the name: `drwxr-xr-x`, plus ` → target` for symlinks.
    static func permissionsLine(_ entry: FileEntry) -> String {
        if entry.kind == .symlink, let target = entry.symlinkTarget, !target.isEmpty {
            return "\(entry.permissionsString) \u{2192} \(target)"
        }
        return entry.permissionsString
    }

    /// SF Symbol for a row.
    static func symbol(_ entry: FileEntry) -> String {
        switch entry.kind {
        case .directory: "folder.fill"
        case .symlink: entry.targetIsDirectory ? "folder.fill.badge.gearshape" : "arrow.up.right.square"
        case .other: "questionmark.square.dashed"
        case .file: fileSymbol(entry.name)
        }
    }

    private static func fileSymbol(_ name: String) -> String {
        switch fileExtension(name).lowercased() {
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp", "svg": "photo"
        case "zip", "gz", "tgz", "bz2", "xz", "tar", "7z", "rar", "zst": "doc.zipper"
        case "sh", "zsh", "bash", "py", "rb", "js", "ts", "swift", "go", "rs", "c", "h", "json", "yml", "yaml", "toml":
            "doc.text.fill"
        case "txt", "log", "md", "conf", "cfg", "ini", "csv": "doc.plaintext.fill"
        case "pdf": "doc.richtext.fill"
        default: "doc.fill"
        }
    }

    // MARK: Transfers

    /// `12.3 MB/s`; empty when the rate is unknown.
    static func rate(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond >= 1 else { return "" }
        return bytes(UInt64(bytesPerSecond)) + "/s"
    }

    /// `8s left`, `3m 05s left`, `1h 02m left`; nil while unknown.
    static func eta(_ seconds: TimeInterval?) -> String? {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
        let total = Int(seconds.rounded(.up))
        if total < 60 { return "\(total)s left" }
        if total < 3600 { return String(format: "%dm %02ds left", total / 60, total % 60) }
        return String(format: "%dh %02dm left", total / 3600, (total % 3600) / 60)
    }

    /// `1.2 MB of 4.0 MB`, or just the bytes done while the total is unknown.
    static func amount(done: Int64, total: Int64) -> String {
        let done = bytes(UInt64(max(0, done)))
        return total > 0 ? "\(done) of \(bytes(UInt64(total)))" : done
    }

    /// The status line of one transfer row.
    static func status(_ row: SFTPTransferRow) -> String {
        switch row.state {
        case .queued: return "Waiting"
        case .completed:
            var text = row.bytesTotal > 0 ? "Done \u{2014} \(bytes(UInt64(row.bytesTotal)))" : "Done"
            if row.skippedSymlinks > 0 {
                text += " \u{00B7} \(row.skippedSymlinks) symlink\(row.skippedSymlinks == 1 ? "" : "s") skipped"
            }
            if row.skippedOthers > 0 {
                text += " \u{00B7} \(row.skippedOthers) other item\(row.skippedOthers == 1 ? "" : "s") skipped"
            }
            if row.renamed > 0 { text += " \u{00B7} \(row.renamed) renamed" }
            return text
        case .cancelled: return "Cancelled"
        case .skipped: return "Skipped (already there)"
        case let .failed(message): return message
        case .running:
            var parts = [amount(done: row.bytesDone, total: row.bytesTotal)]
            if row.filesTotal > 1 { parts.append("\(row.filesDone) of \(row.filesTotal) files") }
            let rate = rate(row.bytesPerSecond)
            if !rate.isEmpty { parts.append(rate) }
            if let eta = eta(row.estimatedTimeRemaining) { parts.append(eta) }
            return parts.joined(separator: " \u{00B7} ")
        }
    }
}

/// One row of the transfer panel: a `TransferProgress` snapshot, or a demo row.
struct SFTPTransferRow: Equatable, Identifiable, Sendable {
    enum State: Equatable, Sendable {
        case queued, running, completed, cancelled, skipped
        case failed(String)

        var isFinished: Bool { self != .queued && self != .running }
    }

    var id: UUID
    var name: String
    var direction: TransferDirection
    var destinationPath: String
    var state: State = .queued
    var bytesDone: Int64 = 0
    var bytesTotal: Int64 = 0
    var filesDone = 0
    var filesTotal = 0
    var bytesPerSecond: Double = 0
    var estimatedTimeRemaining: TimeInterval?
    /// Symbolic links a directory transfer left out (SFTPKit does not follow them).
    var skippedSymlinks = 0
    /// Devices, pipes and items of unknown type it left out.
    var skippedOthers = 0
    /// Items that got another name, because this Mac or the server takes two names for one.
    var renamed = 0
    /// Which ones: `read → read 2`, one per line.
    var renamedList = ""

    var fraction: Double {
        bytesTotal > 0 ? min(1, Double(bytesDone) / Double(bytesTotal)) : (state == .completed ? 1 : 0)
    }

    init(id: UUID = UUID(), name: String, direction: TransferDirection, destinationPath: String) {
        self.id = id
        self.name = name
        self.direction = direction
        self.destinationPath = destinationPath
    }

    init(_ progress: TransferProgress) {
        self.init(id: progress.id, name: progress.name, direction: progress.request.direction, destinationPath: progress.destinationPath)
        state = switch progress.state {
        case .queued: .queued
        case .running: .running
        case .completed: .completed
        case .cancelled: .cancelled
        case .skipped: .skipped
        case let .failed(error): .failed(error.description)
        }
        bytesDone = progress.bytesDone
        bytesTotal = progress.bytesTotal
        filesDone = progress.filesDone
        filesTotal = progress.filesTotal
        bytesPerSecond = progress.bytesPerSecond
        estimatedTimeRemaining = progress.estimatedTimeRemaining
        skippedSymlinks = progress.skippedSymlinkCount
        skippedOthers = progress.skippedOthers.count
        renamed = progress.renamed.count
        renamedList = progress.renamed.prefix(20).map { "\($0.path) \u{2192} \($0.name)" }.joined(separator: "\n")
            + (renamed > 20 ? "\nand \(renamed - 20) more" : "")
    }
}
