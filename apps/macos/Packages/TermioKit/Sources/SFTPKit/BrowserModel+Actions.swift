import Foundation

/// What "Open" did, so the UI can decide what to do with a file (preview, download, ignore).
public enum OpenResult: Sendable, Equatable {
    case navigated
    case file(FileEntry)
    case failed
}

/// A pending delete the UI must confirm (red `Remove` button + `Cancel`).
public struct DeleteConfirmation: Sendable, Equatable {
    public var entries: [FileEntry]
    public var title: String
    public var message: String
}

public extension BrowserModel {
    /// Whether an Actions menu item is enabled for the current selection.
    func isEnabled(_ action: BrowserAction) -> Bool {
        switch action {
        case .open, .rename, .editPermissions: selection.count == 1
        case .copyToTarget, .delete: !selection.isEmpty
        case .selectAll: !visibleEntries.isEmpty
        case .refresh, .newFolder, .toggleHiddenFiles, .close: true
        }
    }

    /// Folders (and symlinks to folders) navigate; files are handed back to the UI.
    @discardableResult
    func open(_ entry: FileEntry) async -> OpenResult {
        guard entry.isNavigable else { return .file(entry) }
        return await navigate(to: entry.path) ? .navigated : .failed
    }

    /// "Copy to target directory": copies the selection into `target.path`, between any two panes
    /// (upload, download, server → server on the same or another host, or this Mac → this Mac).
    func copySelection(to target: BrowserModel, queue: any TransferEnqueuing) async throws -> [TransferID] {
        guard !target.path.isEmpty else { throw SFTPError.failure("The target pane has no directory open") }
        let source = Self.location(of: fileSystem)
        let destination = Self.location(of: target.fileSystem)
        var ids: [TransferID] = []
        for entry in selectedEntries {
            let request: TransferRequest
            if let source, let destination {
                request = TransferRequest(source: source, sourcePath: entry.path, destination: destination, destinationDirectory: target.path)
            } else {
                // A FileBrowsing that is neither local nor an SFTP session: the queue's own client decides.
                let direction: TransferDirection = switch (fileSystem.isRemote, target.fileSystem.isRemote) {
                case (true, false): .download
                case (false, true): .upload
                case (true, true): .remoteCopy
                case (false, false): .localCopy
                }
                request = TransferRequest(direction: direction, sourcePath: entry.path, destinationDirectory: target.path)
            }
            ids.append(await queue.enqueue(request))
        }
        return ids
    }

    /// `.local` for this Mac, `.remote(client)` for an SFTP pane, nil for anything else.
    static func location(of fileSystem: any FileBrowsing) -> TransferLocation? {
        if let remote = fileSystem as? RemoteFileSystem { return .remote(remote.client) }
        return fileSystem.isRemote ? nil : .local
    }

    func rename(_ entry: FileEntry, to newName: String) async {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = Self.validateName(name) {
            lastError = .failure(problem)
            return
        }
        guard name != entry.name else { return }
        let destination = RemotePath.join(RemotePath.parent(entry.path), name)
        do {
            try await fileSystem.rename(entry.path, to: destination)
            await refresh()
            selection = [destination]
        } catch {
            record(error)
        }
    }

    /// nil when nothing is selected.
    func requestDelete() -> DeleteConfirmation? {
        let targets = selectedEntries
        guard let first = targets.first else { return nil }
        let title = targets.count == 1 ? "Delete \u{201C}\(first.name)\u{201D}?" : "Delete \(targets.count) items?"
        let folders = targets.contains { $0.kind == .directory }
        let message = folders
            ? "Folders are deleted with everything in them. This cannot be undone."
            : "This cannot be undone."
        return DeleteConfirmation(entries: targets, title: title, message: message)
    }

    /// Deletes every confirmed entry (continuing past failures), then refreshes.
    func confirmDelete(_ confirmation: DeleteConfirmation) async {
        var failure: (any Error)?
        for entry in confirmation.entries {
            do {
                try await fileSystem.remove(entry)
            } catch {
                failure = failure ?? error
            }
        }
        await refresh()
        if let failure { record(failure) }
    }

    /// "untitled folder", then "untitled folder 2", … avoiding names in the current listing.
    var suggestedNewFolderName: String {
        let base = "untitled folder"
        let names = Set(entries.map(\.name))
        guard names.contains(base) else { return base }
        var counter = 2
        while names.contains("\(base) \(counter)") { counter += 1 }
        return "\(base) \(counter)"
    }

    func newFolder(named name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = Self.validateName(trimmed) {
            lastError = .failure(problem)
            return
        }
        let target = RemotePath.join(path, trimmed)
        do {
            try await fileSystem.makeDirectory(target)
            await refresh()
            selection = [target]
        } catch {
            record(error)
        }
    }

    /// The editor model for the single selected entry.
    func permissionsEditor() -> PermissionMode? {
        guard selection.count == 1, let entry = selectedEntries.first else { return nil }
        return PermissionMode(mode: entry.permissions)
    }

    func applyPermissions(_ mode: PermissionMode) async {
        guard selection.count == 1, let entry = selectedEntries.first else { return }
        do {
            try await fileSystem.setPermissions(entry.path, mode: mode.mode)
            await refresh()
        } catch {
            record(error)
        }
    }

    func selectAll() {
        selection = Set(visibleEntries.map(\.id))
    }

    /// "Show Hidden Files". Hiding them also drops hidden entries from the selection.
    func toggleHiddenFiles() {
        showHidden.toggle()
        if !showHidden {
            let hidden = Set(entries.filter(\.isHidden).map(\.id))
            selection.subtract(hidden)
        }
    }

    /// nil when `name` is a valid single path component, else a user-facing reason.
    static func validateName(_ name: String) -> String? {
        if name.isEmpty { return "The name cannot be empty." }
        if name.contains("/") { return "The name cannot contain \u{201C}/\u{201D}." }
        if name == "." || name == ".." { return "\u{201C}\(name)\u{201D} is not a valid name." }
        return nil
    }
}
