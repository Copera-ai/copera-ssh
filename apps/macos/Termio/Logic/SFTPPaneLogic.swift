import Foundation
import SFTPKit
import TermioCore

/// Which of the two panes.
enum SFTPSide: String, Sendable, CaseIterable {
    case left, right

    var other: SFTPSide { self == .left ? .right : .left }
}

/// One segment of the path bar (`isEllipsis` collapses the middle of a deep path).
struct SFTPPathSegment: Equatable, Sendable, Identifiable {
    var id: String { isEllipsis ? "\u{2026}" + path : path }
    var name: String
    var path: String
    var isEllipsis = false
}

enum SFTPPathBar {
    /// Folder segments of `path` (the root `/` only when it is the whole path). With more than
    /// `maxVisible` segments the middle collapses into one `…` segment that opens its last folder.
    static func segments(_ path: String, maxVisible: Int = 5) -> [SFTPPathSegment] {
        guard !path.isEmpty else { return [] }
        let all = RemotePath.components(path).map { SFTPPathSegment(name: $0.name, path: $0.path) }
        let folders = all.count > 1 ? Array(all.dropFirst()) : all
        let limit = max(3, maxVisible)
        guard folders.count > limit else { return folders }
        let tail = Array(folders.suffix(limit - 2))
        let hidden = folders[folders.count - tail.count - 1]
        return [folders[0], SFTPPathSegment(name: "\u{2026}", path: hidden.path, isEllipsis: true)] + tail
    }

    /// What a typed path means: empty → current, `~`/`~/x` → under home, relative → under current.
    static func resolve(_ typed: String, current: String, home: String?) -> String {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return current }
        if text == "~" { return home.map(RemotePath.normalize) ?? text }
        if text.hasPrefix("~/") {
            guard let home else { return text }
            return RemotePath.normalize(RemotePath.join(home, String(text.dropFirst(2))))
        }
        if text.hasPrefix("/") { return RemotePath.normalize(text) }
        return RemotePath.normalize(RemotePath.join(current.isEmpty ? "/" : current, text))
    }
}

/// Finder-style row selection: click, ⌘-click (toggle), ⇧-click (range from the anchor).
enum SFTPSelection {
    struct Result: Equatable {
        var selection: Set<String>
        var anchor: String?
    }

    /// `state` is the current selection and anchor.
    static func click(_ id: String, ordered: [String], state: Result, command: Bool, shift: Bool) -> Result {
        let current = state.selection, anchor = state.anchor
        if shift, let anchor, let from = ordered.firstIndex(of: anchor), let to = ordered.firstIndex(of: id) {
            let range = Set(ordered[min(from, to) ... max(from, to)])
            return Result(selection: command ? current.union(range) : range, anchor: anchor)
        }
        if command {
            var next = current
            if next.contains(id) { next.remove(id) } else { next.insert(id) }
            return Result(selection: next, anchor: id)
        }
        return Result(selection: [id], anchor: id)
    }

    /// A right-click on a row outside the selection selects just that row; inside, it keeps it.
    static func contextClick(_ id: String, current: Set<String>) -> Set<String> {
        current.contains(id) ? current : [id]
    }

    /// The rows a drag carries: the selection when the dragged row is in it, else just that row.
    static func dragged(_ id: String, current: Set<String>, ordered: [String]) -> [String] {
        guard current.contains(id) else { return [id] }
        return ordered.filter(current.contains)
    }
}

/// Which items a menu shows and whether each is enabled.
enum SFTPMenus {
    enum Context: Equatable, Sendable {
        /// The pane's Actions menu.
        case actions
        /// Right-click on a row.
        case row
        /// Right-click on the empty part of the list.
        case empty
    }

    struct State: Equatable, Sendable {
        var selectionCount: Int
        var hasVisibleEntries: Bool
        /// The other pane is on the opposite side (local ↔ remote) with a folder open.
        var canCopyToTarget: Bool
        var showHidden: Bool
    }

    static func items(_ context: Context) -> [BrowserAction] {
        switch context {
        case .actions: BrowserAction.allCases
        case .row: [.open, .copyToTarget, .rename, .delete, .refresh, .newFolder, .editPermissions]
        case .empty: [.refresh, .newFolder, .toggleHiddenFiles, .selectAll]
        }
    }

    static func isEnabled(_ action: BrowserAction, _ state: State) -> Bool {
        switch action {
        case .open, .rename, .editPermissions: state.selectionCount == 1
        case .copyToTarget: state.selectionCount > 0 && state.canCopyToTarget
        case .delete: state.selectionCount > 0
        case .selectAll: state.hasVisibleEntries
        case .refresh, .newFolder, .toggleHiddenFiles, .close: true
        }
    }

    static func title(_ action: BrowserAction, showHidden: Bool) -> String {
        switch action {
        case .open: "Open"
        case .copyToTarget: "Copy to target directory"
        case .rename: "Rename"
        case .delete: "Delete"
        case .refresh: "Refresh"
        case .newFolder: "New Folder"
        case .toggleHiddenFiles: showHidden ? "Hide Hidden Files" : "Show Hidden Files"
        case .editPermissions: "Edit Permissions"
        case .selectAll: "Select All"
        case .close: "Close"
        }
    }

    static func isDestructive(_ action: BrowserAction) -> Bool { action == .delete || action == .close }
}

/// Upload or download between two panes; nil when both are on the same side.
enum SFTPTransferPlan {
    /// Every pair of sides can copy: to/from a server, server → server (same host or another
    /// one, streamed by SFTPKit) and within this Mac.
    static func direction(sourceIsRemote: Bool, targetIsRemote: Bool) -> TransferDirection {
        switch (sourceIsRemote, targetIsRemote) {
        case (false, true): .upload
        case (true, false): .download
        case (true, true): .remoteCopy
        case (false, false): .localCopy
        }
    }
}

/// What a pane shows right now, for choosing where "Connect with SFTP" goes.
enum SFTPPaneKind: Equatable, Sendable {
    case empty
    case local
    case remote
}

enum SFTPPaneChoice {
    /// The right pane unless it browses Local while the left one is free (empty or remote).
    static func target(left: SFTPPaneKind, right: SFTPPaneKind) -> SFTPSide {
        if right != .local { return .right }
        return left == .local ? .right : .left
    }
}

/// Drag payload between panes: the source side and the dragged paths, one per line.
struct SFTPDragPayload: Equatable, Sendable {
    static let prefix = "termio-sftp-drag:"

    var side: SFTPSide
    var paths: [String]

    var encoded: String { Self.prefix + side.rawValue + "\n" + paths.joined(separator: "\n") }

    static func decode(_ text: String) -> SFTPDragPayload? {
        guard text.hasPrefix(prefix) else { return nil }
        var lines = text.dropFirst(prefix.count).split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard !lines.isEmpty, let side = SFTPSide(rawValue: lines.removeFirst()), !lines.isEmpty else { return nil }
        return SFTPDragPayload(side: side, paths: lines)
    }
}

enum SFTPHostList {
    /// Hosts matching the picker search (label or address), by name.
    static func filter(_ hosts: [Host], query: String) -> [Host] {
        hosts.filter { HostQuery.matches($0, query: query) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }
}

enum SFTPSortHeader {
    /// Clicking the active column flips the direction; another column sorts ascending.
    static func toggled(_ sort: BrowserSort, by key: BrowserSort.Key) -> BrowserSort {
        sort.key == key ? BrowserSort(key: key, ascending: !sort.ascending) : BrowserSort(key: key, ascending: true)
    }

    static func title(_ key: BrowserSort.Key) -> String {
        switch key {
        case .name: "Name"
        case .date: "Date Modified"
        case .size: "Size"
        case .kind: "Kind"
        }
    }
}

enum SFTPFilterText {
    /// The part of `name` the filter matched, for highlighting.
    static func match(_ needle: String, in name: String) -> Range<String.Index>? {
        let trimmed = needle.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return name.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive])
    }
}

/// The "already exists" question, from a `TransferConflict` or a demo.
struct SFTPConflictInfo: Equatable, Sendable {
    var name: String
    var direction: TransferDirection
    var sourceIsDirectory: Bool
    var existingIsDirectory: Bool
    var sourceSize: UInt64
    var existingSize: UInt64
    var sourceModified: Date?
    var existingModified: Date?
    /// A file would replace a folder, or the like: a question of its own that no other answer covers.
    var replacesOtherKind: Bool
    var stoppingLosesExisting: Bool

    init(
        name: String, direction: TransferDirection, sourceIsDirectory: Bool = false, existingIsDirectory: Bool = false,
        sourceSize: UInt64 = 0, existingSize: UInt64 = 0, sourceModified: Date? = nil, existingModified: Date? = nil,
        replacesOtherKind: Bool = false, stoppingLosesExisting: Bool = false
    ) {
        self.name = name
        self.direction = direction
        self.sourceIsDirectory = sourceIsDirectory
        self.existingIsDirectory = existingIsDirectory
        self.sourceSize = sourceSize
        self.existingSize = existingSize
        self.sourceModified = sourceModified
        self.existingModified = existingModified
        self.replacesOtherKind = replacesOtherKind
        self.stoppingLosesExisting = stoppingLosesExisting
    }

    init(_ conflict: TransferConflict) {
        self.init(
            name: conflict.name, direction: conflict.direction, sourceIsDirectory: conflict.sourceIsDirectory,
            existingIsDirectory: conflict.existingIsDirectory, sourceSize: conflict.sourceSize,
            existingSize: conflict.existingSize, sourceModified: conflict.sourceModified,
            existingModified: conflict.existingModified, replacesOtherKind: conflict.replacesOtherKind,
            stoppingLosesExisting: conflict.stoppingLosesExisting
        )
    }
}

/// Text and naming for the "already exists" prompt.
enum SFTPConflictCopy {
    static func title(_ conflict: SFTPConflictInfo) -> String {
        if conflict.replacesOtherKind, conflict.existingIsDirectory {
            return "Replace the folder \u{201C}\(conflict.name)\u{201D}?"
        }
        return "\u{201C}\(conflict.name)\u{201D} already exists"
    }

    static func message(_ conflict: SFTPConflictInfo) -> String {
        let isRemote = conflict.direction == .upload || conflict.direction == .remoteCopy
        let place = isRemote ? "on the server" : "on this Mac"
        if conflict.replacesOtherKind {
            guard conflict.existingIsDirectory else {
                return "Something else with this name is already \(place). Replace deletes it and puts the "
                    + (conflict.sourceIsDirectory ? "folder" : "file") + " in its place."
            }
            return "\u{201C}\(conflict.name)\u{201D} \(place) is a folder. Replace deletes the folder and everything in it, "
                + "and puts a file in its place."
        }
        let warning = conflict.stoppingLosesExisting ? " " + stoppingWarning(conflict) : ""
        if conflict.sourceIsDirectory, conflict.existingIsDirectory {
            return "A folder with this name is already \(place). Overwrite merges the two folders." + warning
        }
        return "A file with this name is already \(place). Overwrite replaces it." + warning
    }

    private static func stoppingWarning(_ conflict: SFTPConflictInfo) -> String {
        conflict.existingIsDirectory
            ? "Files are written over directly here: if the transfer stops, the file being replaced is lost."
            : "It is written over directly here: if the transfer stops, the old file is lost."
    }

    /// One line per side: size and date.
    static func detail(size: UInt64, modified: Date?, isDirectory: Bool) -> String {
        let date = SFTPFormat.date(modified)
        return isDirectory ? "Folder \u{00B7} \(date)" : "\(SFTPFormat.bytes(size)) \u{00B7} \(date)"
    }

    /// The name "Keep both" will use: `name 2.ext`, `name 3.ext`… not in `existing`.
    static func keepBothName(_ name: String, existing: Set<String>) -> String {
        let ext = SFTPFormat.fileExtension(name)
        let base = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        var counter = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            if !existing.contains(candidate) { return candidate }
            counter += 1
        }
    }
}
