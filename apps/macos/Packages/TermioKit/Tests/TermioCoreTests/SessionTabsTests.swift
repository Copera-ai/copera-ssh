import Foundation
@testable import TermioCore
import Testing

@MainActor
struct SessionTabsTests {
    private let vault = VaultID.random()

    private func target() -> SessionTarget { .host(vault: vault, host: .random()) }

    @Test func startsOnVaults() {
        let tabs = SessionTabs()
        #expect(tabs.tabs.isEmpty)
        #expect(tabs.selection == .vaults)
        #expect(tabs.selectedTab == nil)
    }

    @Test func openSelectsAndStartsConnecting() throws {
        let tabs = SessionTabs()
        let id = tabs.open(target(), title: "Web")
        #expect(tabs.selection == .session(id))
        let tab = try #require(tabs.selectedTab)
        #expect(tab.state == .connecting)
        #expect(tab.displayTitle == "Web")
        let background = tabs.open(target(), title: "DB", select: false)
        #expect(tabs.selection == .session(id))
        #expect(tabs.tab(background)?.title == "DB")
    }

    @Test func titlesDedupeAndReuseFreedNumbers() {
        let tabs = SessionTabs()
        let first = tabs.open(target(), title: "Web")
        let second = tabs.open(target(), title: "Web")
        let third = tabs.open(target(), title: "Web")
        #expect(tabs.tabs.map(\.title) == ["Web", "Web (1)", "Web (2)"])
        tabs.close(second)
        let fourth = tabs.open(target(), title: "Web")
        #expect(tabs.tab(fourth)?.title == "Web (1)")
        tabs.close(first)
        let fifth = tabs.open(target(), title: "Web (2)")
        #expect(tabs.tab(fifth)?.title == "Web")
        #expect(tabs.tab(third)?.title == "Web (2)")
    }

    @Test func baseTitle() {
        #expect(SessionTabs.baseTitle(of: "Web (3)") == "Web")
        #expect(SessionTabs.baseTitle(of: "Web") == "Web")
        #expect(SessionTabs.baseTitle(of: "Web(3)") == "Web(3)")
        #expect(SessionTabs.baseTitle(of: "Web (x)") == "Web (x)")
        #expect(SessionTabs.baseTitle(of: "(3)") == "(3)")
    }

    @Test func closeSelectsRightThenLeftThenVaults() {
        let tabs = SessionTabs()
        let first = tabs.open(target(), title: "A")
        let second = tabs.open(target(), title: "B")
        let third = tabs.open(target(), title: "C")
        tabs.selection = .session(second)
        tabs.close(second)
        #expect(tabs.selection == .session(third))
        tabs.close(third)
        #expect(tabs.selection == .session(first))
        tabs.close(first)
        #expect(tabs.selection == .vaults)
    }

    @Test func closeUnselectedKeepsSelection() {
        let tabs = SessionTabs()
        let first = tabs.open(target(), title: "A")
        let second = tabs.open(target(), title: "B")
        tabs.close(first)
        #expect(tabs.selection == .session(second))
        tabs.selection = .sftp
        tabs.close(second)
        #expect(tabs.selection == .sftp)
        tabs.close(UUID())
        #expect(tabs.tabs.isEmpty)
    }

    @Test func closeSelected() {
        let tabs = SessionTabs()
        #expect(!tabs.closeSelected())
        tabs.selection = .sftp
        #expect(!tabs.closeSelected())
        tabs.open(target(), title: "A")
        #expect(tabs.closeSelected())
        #expect(tabs.tabs.isEmpty)
        #expect(tabs.selection == .vaults)
    }

    @Test func selectNumber() {
        let tabs = SessionTabs()
        let first = tabs.open(target(), title: "A")
        let second = tabs.open(target(), title: "B")
        let third = tabs.open(target(), title: "C")
        tabs.select(number: 1)
        #expect(tabs.selection == .vaults)
        tabs.select(number: 2)
        #expect(tabs.selection == .sftp)
        tabs.select(number: 3)
        #expect(tabs.selection == .session(first))
        tabs.select(number: 4)
        #expect(tabs.selection == .session(second))
        tabs.select(number: 9)
        #expect(tabs.selection == .session(third))
        tabs.select(number: 8)
        #expect(tabs.selection == .session(third))
        tabs.select(number: 0)
        #expect(tabs.selection == .session(third))
    }

    @Test func selectNineWithoutSessionsPicksLastHomeTab() {
        let tabs = SessionTabs()
        tabs.select(number: 9)
        #expect(tabs.selection == .sftp)
    }

    @Test func duplicateInsertsAfterSource() throws {
        let tabs = SessionTabs()
        let first = tabs.open(target(), title: "Web")
        let other = tabs.open(target(), title: "DB")
        let copy = try #require(tabs.duplicate(first))
        #expect(tabs.tabs.map(\.id) == [first, copy, other])
        #expect(tabs.tab(copy)?.title == "Web (1)")
        #expect(tabs.tab(copy)?.target == tabs.tab(first)?.target)
        #expect(tabs.selection == .session(copy))
        let copyOfCopy = try #require(tabs.duplicate(copy))
        #expect(tabs.tab(copyOfCopy)?.title == "Web (2)")
        #expect(tabs.duplicate(UUID()) == nil)
        #expect(tabs.duplicate(tabs.openNewTabPage()) == nil)
    }

    @Test func renameAndCustomTitle() throws {
        let tabs = SessionTabs()
        let id = tabs.open(target(), title: "Web")
        tabs.rename(id, to: "  Production shell ")
        let renamed = try #require(tabs.tab(id))
        #expect(renamed.customTitle == "Production shell")
        #expect(renamed.displayTitle == "Production shell")
        #expect(renamed.title == "Web")
        tabs.rename(id, to: "   ")
        #expect(tabs.tab(id)?.displayTitle == "Web")
        tabs.rename(id, to: "Again")
        tabs.rename(id, to: nil)
        #expect(tabs.tab(id)?.customTitle == nil)
    }

    @Test func setState() {
        let tabs = SessionTabs()
        let id = tabs.open(target(), title: "Web")
        tabs.setState(.disconnected, for: id)
        #expect(tabs.tab(id)?.state == .disconnected)
    }

    @Test func openNewTabPageReusesExisting() {
        let tabs = SessionTabs()
        let page = tabs.openNewTabPage()
        #expect(tabs.tab(page)?.isNewTabPage == true)
        #expect(tabs.tab(page)?.title == SessionTabs.newTabTitle)
        tabs.select(number: 1)
        #expect(tabs.openNewTabPage() == page)
        #expect(tabs.selection == .session(page))
        #expect(tabs.tabs.count == 1)
        #expect(tabs.recents.isEmpty)
    }

    @Test func replaceConvertsNewTabPage() throws {
        let tabs = SessionTabs()
        tabs.open(target(), title: "Web")
        let page = tabs.openNewTabPage()
        tabs.rename(page, to: "Scratch")
        let host = target()
        tabs.replace(page, with: host, title: "Web")
        let tab = try #require(tabs.tab(page))
        #expect(!tab.isNewTabPage)
        #expect(tab.target == host)
        #expect(tab.title == "Web (1)")
        #expect(tab.customTitle == nil)
        #expect(tab.state == .connecting)
        #expect(tabs.selection == .session(page))
        #expect(tabs.recents.first?.target == host)
        let next = tabs.openNewTabPage()
        #expect(next != page)
    }

    @Test func replaceKeepsOwnTitle() {
        let tabs = SessionTabs()
        let id = tabs.open(target(), title: "Web")
        tabs.replace(id, with: target(), title: "Web")
        #expect(tabs.tab(id)?.title == "Web")
    }

    @Test func recentsAreCappedAndDeduped() throws {
        let tabs = SessionTabs()
        let repeated = target()
        tabs.open(repeated, title: "Repeated (2)")
        for index in 0..<12 { tabs.open(target(), title: "Host \(index)") }
        #expect(tabs.recents.count == 10)
        #expect(!tabs.recents.contains { $0.target == repeated })
        #expect(tabs.recents.first?.title == "Host 11")

        tabs.open(repeated, title: "Repeated")
        tabs.open(repeated, title: "Repeated")
        #expect(tabs.recents.count == 10)
        #expect(tabs.recents.filter { $0.target == repeated }.count == 1)
        let first = try #require(tabs.recents.first)
        #expect(first.target == repeated)
        #expect(first.title == "Repeated")

        let quick = SessionTarget.quickConnect(QuickConnectTarget(address: "198.51.100.9"))
        tabs.open(quick, title: "198.51.100.9")
        #expect(tabs.recents.first?.target == quick)
    }

    @Test func removeTabsWherePredicate() {
        let tabs = SessionTabs()
        let gone = SessionTarget.host(vault: vault, host: .random())
        tabs.open(gone, title: "Gone")
        let kept = tabs.open(target(), title: "Kept")
        tabs.open(gone, title: "Gone")
        tabs.removeTabs { $0.target == gone }
        #expect(tabs.tabs.map(\.id) == [kept])
        #expect(tabs.selection == .session(kept))
    }
}
