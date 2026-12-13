import Foundation
import Observation

/// Sort order of a pane. Folders (and symlinks to folders) always come first.
public struct BrowserSort: Sendable, Hashable {
    public enum Key: String, Sendable, CaseIterable { case name, date, size, kind }

    public var key: Key
    public var ascending: Bool

    public init(key: Key = .name, ascending: Bool = true) {
        self.key = key
        self.ascending = ascending
    }

    /// True when `lhs` sorts before `rhs`.
    public func areInIncreasingOrder(_ lhs: FileEntry, _ rhs: FileEntry) -> Bool {
        if lhs.isNavigable != rhs.isNavigable { return lhs.isNavigable }
        let order = compare(lhs, rhs)
        if order == .orderedSame {
            // Stable tie-break by name, always ascending, then by path.
            let byName = lhs.name.localizedStandardCompare(rhs.name)
            return byName == .orderedSame ? lhs.path < rhs.path : byName == .orderedAscending
        }
        return ascending ? order == .orderedAscending : order == .orderedDescending
    }

    private func compare(_ lhs: FileEntry, _ rhs: FileEntry) -> ComparisonResult {
        switch key {
        case .name:
            return lhs.name.localizedStandardCompare(rhs.name)
        case .date:
            return Self.compare(lhs.modified ?? .distantPast, rhs.modified ?? .distantPast)
        case .size:
            return Self.compare(lhs.size, rhs.size)
        case .kind:
            let lk = Self.kindLabel(lhs), rk = Self.kindLabel(rhs)
            return lk == rk ? .orderedSame : (lk < rk ? .orderedAscending : .orderedDescending)
        }
    }

    /// Kind = entry kind, then lowercased extension (`file:txt`, `symlink:`, …).
    static func kindLabel(_ entry: FileEntry) -> String {
        let ext = RemotePath.splitExtension(entry.name).1.lowercased()
        return "\(entry.kind.rawValue):\(ext)"
    }

    private static func compare<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        lhs == rhs ? .orderedSame : (lhs < rhs ? .orderedAscending : .orderedDescending)
    }
}

/// One clickable segment of the breadcrumb bar.
public struct Breadcrumb: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public var name: String
    public var path: String

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

/// The SFTP Actions menu, 1:1.
public enum BrowserAction: String, Sendable, CaseIterable {
    case open, copyToTarget, rename, delete, refresh, newFolder, toggleHiddenFiles, editPermissions, selectAll, close
}

/// State of one pane (local or remote). Views bind to it; every action is an async method.
@Observable
@MainActor
public final class BrowserModel {
    public let fileSystem: any FileBrowsing

    /// Current directory (absolute). Empty until `load()` succeeds.
    public private(set) var path: String = ""
    /// Raw listing of `path`, unsorted and unfiltered.
    public private(set) var entries: [FileEntry] = []
    public var sort = BrowserSort()
    public var showHidden = false
    public var filterText = ""
    public var selection: Set<FileEntry.ID> = []
    public private(set) var isLoading = false
    /// The last failure, for an alert or inline banner. Cleared by the next successful action.
    public var lastError: SFTPError?

    public var isEditingPath = false
    public var editablePath = ""

    private(set) var backStack: [String] = []
    private(set) var forwardStack: [String] = []
    private var loadGeneration = 0

    public init(fileSystem: any FileBrowsing) {
        self.fileSystem = fileSystem
    }

    // MARK: - Derived state

    /// What the list shows: hidden files and filter text applied, then sorted.
    public var visibleEntries: [FileEntry] {
        let needle = filterText.trimmingCharacters(in: .whitespaces)
        let filtered = entries.filter { entry in
            (showHidden || !entry.isHidden)
                && (needle.isEmpty || entry.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil)
        }
        return filtered.sorted(by: sort.areInIncreasingOrder)
    }

    /// Selected entries in display order.
    public var selectedEntries: [FileEntry] {
        entries.filter { selection.contains($0.id) }.sorted(by: sort.areInIncreasingOrder)
    }

    public var breadcrumbs: [Breadcrumb] {
        guard !path.isEmpty else { return [] }
        return RemotePath.components(path).map { Breadcrumb(name: $0.name, path: $0.path) }
    }

    public var canGoBack: Bool { !backStack.isEmpty }
    public var canGoForward: Bool { !forwardStack.isEmpty }
    public var canGoUp: Bool { !path.isEmpty && path != "/" }

    // MARK: - Navigation

    /// Opens the home directory.
    public func load() async {
        do {
            let home = try await fileSystem.homeDirectory()
            await navigate(to: home)
        } catch {
            record(error)
        }
    }

    /// Canonicalizes and lists `target`. On failure the pane keeps its current path.
    @discardableResult
    public func navigate(to target: String) async -> Bool {
        await go(to: target, history: .push)
    }

    public func goBack() async {
        guard let previous = backStack.last else { return }
        if await go(to: previous, history: .back) { backStack.removeLast() }
    }

    public func goForward() async {
        guard let next = forwardStack.last else { return }
        if await go(to: next, history: .forward) { forwardStack.removeLast() }
    }

    public func goUp() async {
        guard canGoUp else { return }
        await navigate(to: RemotePath.parent(path))
    }

    /// Re-lists the current directory, keeping the selection for entries that still exist.
    public func refresh() async {
        guard !path.isEmpty else { return }
        _ = await go(to: path, history: .none)
    }

    // MARK: - Editable path

    public func beginEditingPath() {
        editablePath = path
        isEditingPath = true
    }

    public func cancelEditingPath() {
        isEditingPath = false
        editablePath = path
    }

    /// Navigates to the typed path. On failure the path stays editable and `lastError` is set.
    @discardableResult
    public func commitEditedPath() async -> Bool {
        let ok = await navigate(to: editablePath)
        if ok { isEditingPath = false }
        return ok
    }

    // MARK: - Internals

    enum HistoryMove { case push, back, forward, none }

    private func go(to target: String, history: HistoryMove) async -> Bool {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        defer { if generation == loadGeneration { isLoading = false } }
        do {
            let resolved = try await fileSystem.canonicalize(target)
            let listing = try await fileSystem.list(resolved)
            guard generation == loadGeneration else { return false } // a newer navigation won
            apply(listing: listing, at: resolved, history: history)
            return true
        } catch {
            if generation == loadGeneration { record(error) }
            return false
        }
    }

    private func apply(listing: [FileEntry], at resolved: String, history: HistoryMove) {
        let changed = resolved != path
        if changed, !path.isEmpty {
            switch history {
            case .push:
                backStack.append(path)
                forwardStack.removeAll()
            case .back:
                forwardStack.append(path)
            case .forward:
                backStack.append(path)
            case .none:
                break
            }
        }
        path = resolved
        entries = listing
        if changed {
            selection.removeAll()
            editablePath = resolved
        } else {
            let ids = Set(listing.map(\.id))
            selection.formIntersection(ids)
        }
        lastError = nil
    }

    func record(_ error: any Error) {
        lastError = (error as? SFTPError) ?? .failure(String(describing: error))
    }
}
