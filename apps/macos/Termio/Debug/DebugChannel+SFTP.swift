#if DEBUG
import Foundation
import SFTPKit
import TermioCore

/// SFTP debug commands (verb `sftp`). Each one switches to the SFTP tab first.
///
///     sftp fixture                     both panes on a temp fixture tree (left `local/`, right `server/`)
///     sftp host <label>                connect the right pane to a vault host
///     sftp local left|right            open Local in a pane
///     sftp localat <path>              open Local in the left pane at <path> (live download tests)
///     sftp picker left|right           show the host picker in a pane
///     sftp actions left|right          open a pane's Actions menu (in-window, shows in captures)
///     sftp context <name>|empty        right-click menu for a row (right pane first, then left) or empty area
///     sftp select <name>               select a row (right pane first, then left)
///     sftp rename | delete | permissions | newfolder    act on the selection (first file when none)
///     sftp filter <text>               filter the right pane (empty text clears)
///     sftp sort name|date|size|kind    sort the right pane (again flips the direction)
///     sftp path                        edit the right pane's path as text
///     sftp hidden                      toggle hidden files in the right pane
///     sftp queue demo                  fake transfers plus a conflict prompt
///     sftp queue folder                the question before a file replaces a folder
///     sftp queue collapse              collapse / expand the transfer panel
///     sftp upload <localpath>          real upload into the right pane's folder
///     sftp download <name>             real download of a right-pane entry into the left pane's folder
///     sftp close left|right            close a pane (disconnects; no ssh left)
///     sftp renameto <old> <new>        commit a rename (as Return in the inline field does)
///     sftp confirmdelete               press Delete in the open delete confirmation
///     sftp dismiss                     close menus and dialogs
extension DebugChannelNSView {
    // A flat command table reads best as one switch; it is DEBUG-only test plumbing.
    // Returns false when `verb` is not `sftp`.
    // swiftlint:disable:next cyclomatic_complexity
    func runSFTP(_ verb: String, _ arg: String, model: AppModel) -> Bool {
        guard verb == "sftp" else { return false }
        guard let content = model.seams.sftpContent as? SFTPContent else {
            log.error("sftp: live SFTP content is not installed")
            return true
        }
        model.tabs.selection = .sftp
        let workspace = content.workspace
        let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
        let command = parts.first ?? ""
        let rest = parts.count > 1 ? parts[1] : ""
        let side = SFTPSide(rawValue: rest) ?? .right
        switch command {
        case "fixture": Task { await Self.openFixture(workspace) }
        case "host":
            if let host = model.snapshot.hosts.values.first(where: { $0.displayName == rest }) {
                workspace.connect(.right, to: host)
            } else {
                log.error("sftp host: no host \(rest, privacy: .public)")
            }
        case "local": workspace.openLocal(side)
        case "localat": Task { await workspace.left.openLocal(home: (rest as NSString).expandingTildeInPath) }
        case "picker": workspace.pane(side).isPicking = true
        case "actions":
            let frame = workspace.pane(side).actionsFrame
            workspace.menu = SFTPMenuRequest(
                side: side, context: .actions, rowID: nil, origin: CGPoint(x: frame.maxX - SFTPMenuView.width, y: frame.maxY + 6)
            )
        case "context": openContextMenu(rest, workspace)
        case "select":
            if let (pane, entry) = Self.find(rest, workspace) { pane.browser?.selection = [entry.id] }
        case "rename", "delete", "permissions", "newfolder": act(command, workspace)
        case "filter": workspace.right.browser?.filterText = rest
        case "sort":
            if let key = BrowserSort.Key(rawValue: rest), let browser = workspace.right.browser {
                browser.sort = SFTPSortHeader.toggled(browser.sort, by: key)
            }
        case "path": workspace.right.browser?.beginEditingPath()
        case "hidden": workspace.right.browser?.toggleHiddenFiles()
        case "queue":
            if rest == "collapse" {
                workspace.transfers.isCollapsed.toggle()
            } else if rest == "folder" {
                let info = SFTPConflictInfo(name: "site", direction: .upload, existingIsDirectory: true, sourceSize: 18432, replacesOtherKind: true)
                Task { _ = await workspace.transfers.ask(info, isDemo: true) }
            } else { workspace.transfers.startDemo() }
        case "upload": workspace.upload(localPath: (rest as NSString).expandingTildeInPath)
        case "download": workspace.download(name: rest)
        case "close": workspace.close(side)
        case "renameto":
            // `renameto <old> <new>`: what pressing Return in the inline rename field does.
            let names = rest.split(separator: " ").map(String.init)
            if names.count == 2, let (pane, entry) = Self.find(names[0], workspace) {
                pane.browser?.selection = [entry.id]
                pane.beginRename()
                pane.renameText = names[1]
                Task { await pane.commitRename() }
            }
        case "confirmdelete":
            if case let .delete(side, confirmation) = workspace.modal { workspace.confirmDelete(side, confirmation) }
        case "dismiss":
            workspace.menu = nil
            workspace.modal = nil
        default: log.error("unknown sftp command: \(arg, privacy: .public)")
        }
        return true
    }

    private func act(_ command: String, _ workspace: SFTPWorkspace) {
        let pane = workspace.right.browser == nil ? workspace.left : workspace.right
        guard let browser = pane.browser else { return }
        if browser.selection.isEmpty, command != "newfolder",
           let first = browser.visibleEntries.first(where: { !$0.isNavigable }) ?? browser.visibleEntries.first {
            browser.selection = [first.id]
        }
        let actions: [String: BrowserAction] = [
            "rename": .rename, "delete": .delete, "permissions": .editPermissions, "newfolder": .newFolder,
        ]
        if let action = actions[command] { workspace.perform(action, on: pane.side) }
    }

    private func openContextMenu(_ name: String, _ workspace: SFTPWorkspace) {
        if name == "empty" || name.isEmpty {
            let list = workspace.right.listFrame
            workspace.menu = SFTPMenuRequest(
                side: .right, context: .empty, rowID: nil, origin: CGPoint(x: list.midX - 40, y: list.maxY - 220)
            )
            return
        }
        guard let (pane, entry) = Self.find(name, workspace), let browser = pane.browser else {
            log.error("sftp context: no row \(name, privacy: .public)")
            return
        }
        let index = browser.visibleEntries.firstIndex(where: { $0.id == entry.id }) ?? 0
        let rowTop = pane.listFrame.minY + CGFloat(index + (browser.canGoUp ? 1 : 0)) * SFTPColumns.rowHeight
        pane.contextRowID = entry.id
        workspace.menu = SFTPMenuRequest(
            side: pane.side, context: .row, rowID: entry.id,
            origin: CGPoint(x: pane.listFrame.minX + 140, y: min(rowTop + 30, pane.listFrame.maxY - 320))
        )
    }

    private static func find(_ name: String, _ workspace: SFTPWorkspace) -> (SFTPPane, FileEntry)? {
        for pane in [workspace.right, workspace.left] {
            if let entry = pane.browser?.visibleEntries.first(where: { $0.name == name }) { return (pane, entry) }
        }
        return nil
    }

    /// A small invented tree under the temp folder: folders, files of several kinds and sizes, a
    /// hidden file, a symlink and a name both sides share (for the conflict prompt).
    private static func openFixture(_ workspace: SFTPWorkspace) async {
        workspace.started = true
        let root = (NSTemporaryDirectory() as NSString).appendingPathComponent("sftp-fixture")
        let manager = FileManager.default
        try? manager.removeItem(atPath: root)
        let files: [(String, Int)] = [
            ("local/projects/readme.md", 2_400), ("local/projects/app/main.swift", 8_200),
            ("local/photos/beach.jpg", 1_450_000), ("local/notes.txt", 21), ("local/backup.tar.gz", 12_300_000),
            ("local/.hidden-config", 64), ("local/report.pdf", 310_000),
            ("server/srv/www/index.html", 5_100), ("server/logs/app.log", 560_000), ("server/logs/error.log", 9_370),
            ("server/notes.txt", 48), ("server/deploy.sh", 1_200), ("server/.profile", 220), ("server/data.json", 73_000),
        ]
        for (path, size) in files {
            let full = (root as NSString).appendingPathComponent(path)
            try? manager.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            manager.createFile(atPath: full, contents: Data(repeating: 0x61, count: size))
        }
        try? manager.createDirectory(atPath: (root as NSString).appendingPathComponent("server/empty"), withIntermediateDirectories: true)
        try? manager.createSymbolicLink(
            atPath: (root as NSString).appendingPathComponent("server/current"), withDestinationPath: "srv/www"
        )
        chmod((root as NSString).appendingPathComponent("server/deploy.sh"), 0o755)
        await workspace.left.openLocal(home: (root as NSString).appendingPathComponent("local"), fixture: true)
        await workspace.right.openLocal(home: (root as NSString).appendingPathComponent("server"), fixture: true)
    }
}
#endif
