import AppKit
import Foundation
import Observation
import SFTPKit
import TermioCore

/// Dialogs drawn over the SFTP tab.
enum SFTPModal: Identifiable {
    case delete(SFTPSide, DeleteConfirmation)
    case permissions(SFTPSide, FileEntry)
    case newFolder(SFTPSide, suggested: String)

    var id: String {
        switch self {
        case let .delete(side, confirmation): "delete-\(side)-\(confirmation.entries.map(\.id).joined())"
        case let .permissions(side, entry): "perm-\(side)-\(entry.id)"
        case let .newFolder(side, _): "folder-\(side)"
        }
    }
}

/// An in-window menu (Actions or a context menu), drawn by the SFTP view so it shows in window
/// captures. `row` is the right-clicked row for `.row` menus.
struct SFTPMenuRequest: Equatable {
    var side: SFTPSide
    var context: SFTPMenus.Context
    var rowID: String?
    /// Where to draw it, in the SFTP view's coordinates (top-left of the menu).
    var origin: CGPoint
}

/// The SFTP tab's long-lived state: both panes, the transfer list, menus and dialogs.
@MainActor
@Observable
final class SFTPWorkspace {
    let services: AppServices
    let transfers = SFTPTransferCenter()
    let left: SFTPPane
    let right: SFTPPane
    var modal: SFTPModal?
    var menu: SFTPMenuRequest?
    @ObservationIgnored var started = false

    init(services: AppServices) {
        self.services = services
        left = SFTPPane(side: .left, transfers: transfers)
        right = SFTPPane(side: .right, transfers: transfers)
        transfers.onCompleted = { [weak self] row in self?.refreshDestination(of: row) }
    }

    func pane(_ side: SFTPSide) -> SFTPPane { side == .left ? left : right }

    /// First appearance: the left pane opens Local.
    func startIfNeeded() {
        guard !started else { return }
        started = true
        Task { await left.openLocal() }
    }

    /// Host context menu › Connect › with SFTP: the right pane (or the free one) connects to `host`.
    func open(host: Host) {
        started = true
        let side = SFTPPaneChoice.target(left: left.kind, right: right.kind)
        let target = pane(side)
        target.isPicking = false
        Task {
            if left.kind == .empty, side == .right, left.connector == nil { await left.openLocal() }
            await target.connect(to: host, services: services)
        }
    }

    func connect(_ side: SFTPSide, to host: Host) {
        let target = pane(side)
        target.isPicking = false
        Task { await target.connect(to: host, services: services) }
    }

    func openLocal(_ side: SFTPSide) {
        pane(side).isPicking = false
        Task { await pane(side).openLocal() }
    }

    func close(_ side: SFTPSide) {
        Task { await pane(side).close() }
    }

    // MARK: - Actions

    /// Whether the other pane can receive a copy of this pane's selection.
    func canCopy(from side: SFTPSide) -> Bool {
        guard let source = pane(side).browser, let target = pane(side.other).browser, !target.path.isEmpty else { return false }
        return source !== target
    }

    func menuState(_ side: SFTPSide) -> SFTPMenus.State {
        pane(side).menuState(canCopyToTarget: canCopy(from: side))
    }

    /// Runs an Actions / context menu item. `rowID` is the right-clicked row, which becomes the
    /// selection unless it is already part of it.
    func perform(_ action: BrowserAction, on side: SFTPSide, rowID: String? = nil) {
        menu = nil
        let pane = pane(side)
        guard let browser = pane.browser else {
            if action == .close { close(side) }
            return
        }
        if let rowID { browser.selection = SFTPSelection.contextClick(rowID, current: browser.selection) }
        switch action {
        case .open: openSelection(side)
        case .copyToTarget: copySelection(from: side)
        case .rename: pane.beginRename()
        case .delete:
            if let confirmation = browser.requestDelete() { modal = .delete(side, confirmation) }
        case .refresh: Task { await browser.refresh() }
        case .newFolder: modal = .newFolder(side, suggested: browser.suggestedNewFolderName)
        case .toggleHiddenFiles: browser.toggleHiddenFiles()
        case .editPermissions:
            if browser.selection.count == 1, let entry = browser.selectedEntries.first { modal = .permissions(side, entry) }
        case .selectAll: browser.selectAll()
        case .close: close(side)
        }
    }

    func open(_ entry: FileEntry, in side: SFTPSide) {
        guard let browser = pane(side).browser else { return }
        Task {
            guard case .file = await browser.open(entry) else { return }
            if !browser.fileSystem.isRemote {
                NSWorkspace.shared.open(URL(fileURLWithPath: entry.path))
            } else if canCopy(from: side) {
                // A remote file opens by downloading it into the other pane's folder.
                browser.selection = [entry.id]
                copySelection(from: side)
            } else {
                pane(side).notice = "Open a Local pane on the other side to download \u{201C}\(entry.name)\u{201D}."
            }
        }
    }

    private func openSelection(_ side: SFTPSide) {
        guard let entry = pane(side).browser?.selectedEntries.first else { return }
        open(entry, in: side)
    }

    /// Copy to target directory: the selection goes to the other pane's folder.
    func copySelection(from side: SFTPSide) {
        let source = pane(side), target = pane(side.other)
        guard let browser = source.browser, let destination = target.browser else { return }
        let queue = source.queue ?? target.queue ?? transfers.localQueue
        Task {
            do {
                _ = try await browser.copySelection(to: destination, queue: queue)
            } catch {
                source.notice = (error as? SFTPError)?.description ?? "\(error)"
            }
        }
    }

    /// Paths dropped on a pane: from the other pane (payload) or from Finder (local paths).
    func drop(paths: [String], from sourceSide: SFTPSide?, onto side: SFTPSide, folder: String? = nil) {
        guard let destination = pane(side).browser, !paths.isEmpty else { return }
        if sourceSide == side { return }
        let directory = folder ?? destination.path
        let sourcePane = sourceSide.map(pane)
        // Explicit sides: Finder and local panes are this Mac, remote panes their own session,
        // so server → server works between two hosts as well as within one.
        let source: TransferLocation = sourcePane?.remote.map { .remote($0.client) } ?? .local
        let target: TransferLocation = self.pane(side).remote.map { .remote($0.client) } ?? .local
        let queue = sourcePane?.queue ?? self.pane(side).queue ?? transfers.localQueue
        Task {
            for path in paths {
                await queue.enqueue(TransferRequest(source: source, sourcePath: path, destination: target, destinationDirectory: directory))
            }
        }
    }

    /// Upload a local path into the right pane's folder (debug and tests).
    func upload(localPath: String, to side: SFTPSide = .right) {
        drop(paths: [localPath], from: nil, onto: side)
    }

    /// Download an entry of the right pane into the left pane's folder.
    func download(name: String, from side: SFTPSide = .right) {
        guard let browser = pane(side).browser, let entry = browser.entries.first(where: { $0.name == name }) else { return }
        drop(paths: [entry.path], from: side, onto: side.other)
    }

    // MARK: - Dialog results

    func confirmDelete(_ side: SFTPSide, _ confirmation: DeleteConfirmation) {
        modal = nil
        guard let browser = pane(side).browser else { return }
        Task { await browser.confirmDelete(confirmation) }
    }

    func applyPermissions(_ side: SFTPSide, entry: FileEntry, mode: PermissionMode) {
        modal = nil
        guard let browser = pane(side).browser else { return }
        browser.selection = [entry.id]
        Task { await browser.applyPermissions(mode) }
    }

    func createFolder(_ side: SFTPSide, named name: String) {
        modal = nil
        guard let browser = pane(side).browser else { return }
        Task { await browser.newFolder(named: name) }
    }

    // MARK: - Internals

    private func refreshDestination(of row: SFTPTransferRow) {
        let folder = RemotePath.parent(row.destinationPath)
        for pane in [left, right] {
            guard let browser = pane.browser, browser.path == folder else { continue }
            let landsOnServer = row.direction == .upload || row.direction == .remoteCopy
            if pane.isRemote == landsOnServer { Task { await browser.refresh() } }
        }
    }
}
