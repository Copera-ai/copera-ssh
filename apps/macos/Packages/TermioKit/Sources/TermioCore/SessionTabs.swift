import Foundation
import Observation

/// What the window shows: one of the two fixed home tabs or a session tab.
public enum TabSelection: Hashable, Sendable {
    case vaults
    case sftp
    case session(UUID)
}

/// Lifecycle of a session tab, as the tab bar draws it.
public enum SessionState: Hashable, Sendable {
    /// Green tab, connecting screen.
    case connecting
    case connected
    /// Dropped connection: reload glyph on the tab (red dot when inactive).
    case disconnected
    case failed
}

/// What a session tab is about.
public enum SessionTarget: Hashable, Sendable {
    /// The `+` page: search hosts or tabs, recent sessions.
    case newTab
    case host(vault: VaultID, host: ItemID)
    case quickConnect(QuickConnectTarget)
}

public struct SessionTab: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var target: SessionTarget
    /// Title derived from the host (`label (1)` for a second session).
    public var title: String
    /// Set by Rename; wins over `title`.
    public var customTitle: String?
    public var state: SessionState
    public var openedAt: Date

    public var displayTitle: String { customTitle.nonBlank ?? title }
    public var isNewTabPage: Bool { target == .newTab }
}

/// A host the user connected to, for the New-tab page's recent list.
public struct RecentSession: Hashable, Sendable {
    public var target: SessionTarget
    public var title: String
    public var date: Date
}

/// Tab bar state: fixed Vaults and SFTP tabs, then session tabs. Pure logic; the views and the
/// session layer (Phase 5) drive it.
@MainActor
@Observable
public final class SessionTabs {
    public static let newTabTitle = "New Tab"

    public private(set) var tabs: [SessionTab] = []
    public var selection: TabSelection = .vaults
    public private(set) var recents: [RecentSession] = []

    public init() {}

    public var selectedTab: SessionTab? {
        guard case let .session(id) = selection else { return nil }
        return tabs.first { $0.id == id }
    }

    public func tab(_ id: UUID) -> SessionTab? { tabs.first { $0.id == id } }

    /// Opens a connecting session for a host and selects it. A second session to the same title
    /// becomes `title (1)`, then `(2)`, reusing the smallest free number.
    @discardableResult
    public func open(_ target: SessionTarget, title: String, select: Bool = true) -> UUID {
        let tab = SessionTab(
            id: UUID(), target: target, title: uniqueTitle(for: title), state: .connecting, openedAt: Date()
        )
        tabs.append(tab)
        recordRecent(target, title: title)
        if select { selection = .session(tab.id) }
        return tab.id
    }

    /// Opens the New-tab page (`+`, ⌘T). Reuses an existing blank page if there is one.
    @discardableResult
    public func openNewTabPage() -> UUID {
        if let existing = tabs.first(where: \.isNewTabPage) {
            selection = .session(existing.id)
            return existing.id
        }
        let tab = SessionTab(id: UUID(), target: .newTab, title: Self.newTabTitle, state: .connected, openedAt: Date())
        tabs.append(tab)
        selection = .session(tab.id)
        return tab.id
    }

    /// Turns a New-tab page into a session in place (choosing a host from the page).
    public func replace(_ id: UUID, with target: SessionTarget, title: String) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[index].title = ""
        tabs[index].title = uniqueTitle(for: title)
        tabs[index].target = target
        tabs[index].state = .connecting
        tabs[index].customTitle = nil
        recordRecent(target, title: title)
        selection = .session(id)
    }

    @discardableResult
    public func duplicate(_ id: UUID) -> UUID? {
        guard let tab = tab(id), !tab.isNewTabPage else { return nil }
        let base = Self.baseTitle(of: tab.title)
        let newID = UUID()
        let copy = SessionTab(id: newID, target: tab.target, title: uniqueTitle(for: base), state: .connecting, openedAt: Date())
        if let index = tabs.firstIndex(where: { $0.id == id }) { tabs.insert(copy, at: index + 1) }
        selection = .session(newID)
        return newID
    }

    public func rename(_ id: UUID, to title: String?) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[index].customTitle = title.nonBlank
    }

    public func setState(_ state: SessionState, for id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[index].state = state
    }

    /// Closes a tab. If it was selected, the right neighbour becomes active, else the left one,
    /// else Vaults.
    public func close(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: index)
        guard selection == .session(id) else { return }
        if tabs.indices.contains(index) {
            selection = .session(tabs[index].id)
        } else if let last = tabs.last {
            selection = .session(last.id)
        } else {
            selection = .vaults
        }
    }

    /// Closes the selected session tab (⌘W). Returns false on a home tab (nothing to close).
    @discardableResult
    public func closeSelected() -> Bool {
        guard case let .session(id) = selection else { return false }
        close(id)
        return true
    }

    /// ⌘1…⌘9: 1 = Vaults, 2 = SFTP, 3… = session tabs in order. ⌘9 always picks the last tab.
    public func select(number: Int) {
        guard number >= 1 else { return }
        let all: [TabSelection] = [.vaults, .sftp] + tabs.map { .session($0.id) }
        if number == 9 {
            selection = all.last ?? .vaults
        } else if all.indices.contains(number - 1) {
            selection = all[number - 1]
        }
    }

    /// Removes tabs whose host no longer exists (after a host is removed).
    public func removeTabs(where predicate: (SessionTab) -> Bool) {
        for tab in tabs where predicate(tab) { close(tab.id) }
    }

    func uniqueTitle(for title: String) -> String {
        let base = Self.baseTitle(of: title)
        let used = Set(tabs.map(\.title))
        guard used.contains(base) else { return base }
        var number = 1
        while used.contains("\(base) (\(number))") { number += 1 }
        return "\(base) (\(number))"
    }

    /// `name (3)` → `name`.
    static func baseTitle(of title: String) -> String {
        guard title.hasSuffix(")"), let open = title.lastIndex(of: "("), open > title.startIndex,
              title[title.index(before: open)] == " ",
              Int(title[title.index(after: open)..<title.index(before: title.endIndex)]) != nil
        else { return title }
        return String(title[..<title.index(before: open)])
    }

    private func recordRecent(_ target: SessionTarget, title: String) {
        recents.removeAll { $0.target == target }
        recents.insert(RecentSession(target: target, title: Self.baseTitle(of: title), date: Date()), at: 0)
        if recents.count > 10 { recents.removeLast(recents.count - 10) }
    }
}
