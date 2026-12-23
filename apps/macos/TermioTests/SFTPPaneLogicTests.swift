import Foundation
import SFTPKit
import Testing
import TermioCore

@Suite struct SFTPPaneLogicTests {
    @Test func pathSegments() {
        #expect(SFTPPathBar.segments("").isEmpty)
        #expect(SFTPPathBar.segments("/").map(\.name) == ["/"])
        #expect(SFTPPathBar.segments("/home/dev").map(\.path) == ["/home", "/home/dev"])
        let deep = SFTPPathBar.segments("/a/b/c/d/e/f/g", maxVisible: 5)
        #expect(deep.map(\.name) == ["a", "\u{2026}", "e", "f", "g"])
        #expect(deep[1].isEllipsis)
        #expect(deep[1].path == "/a/b/c/d")
    }

    @Test func typedPaths() {
        #expect(SFTPPathBar.resolve("", current: "/srv", home: "/home/dev") == "/srv")
        #expect(SFTPPathBar.resolve("~", current: "/srv", home: "/home/dev") == "/home/dev")
        #expect(SFTPPathBar.resolve("~/logs/", current: "/srv", home: "/home/dev") == "/home/dev/logs")
        #expect(SFTPPathBar.resolve("../etc", current: "/srv/www", home: nil) == "/srv/etc")
        #expect(SFTPPathBar.resolve(" /var//log/. ", current: "/", home: nil) == "/var/log")
        #expect(SFTPPathBar.resolve("~", current: "/", home: nil) == "~")
    }

    @Test func selectionClicks() {
        let ordered = ["a", "b", "c", "d"]
        var result = SFTPSelection.click("b", ordered: ordered, state: .init(selection: [], anchor: nil), command: false, shift: false)
        #expect(result == .init(selection: ["b"], anchor: "b"))
        result = SFTPSelection.click("d", ordered: ordered, state: result, command: false, shift: true)
        #expect(result.selection == ["b", "c", "d"])
        result = SFTPSelection.click("c", ordered: ordered, state: result, command: true, shift: false)
        #expect(result.selection == ["b", "d"])
        #expect(result.anchor == "c")
        result = SFTPSelection.click("a", ordered: ordered, state: .init(selection: ["d"], anchor: "b"), command: true, shift: true)
        #expect(result.selection == ["a", "b", "d"])
        #expect(SFTPSelection.contextClick("a", current: ["b", "c"]) == ["a"])
        #expect(SFTPSelection.contextClick("b", current: ["b", "c"]) == ["b", "c"])
        #expect(SFTPSelection.dragged("c", current: ["d", "b", "c"], ordered: ordered) == ["b", "c", "d"])
        #expect(SFTPSelection.dragged("a", current: ["b"], ordered: ordered) == ["a"])
    }

    @Test func menuItemsAndAvailability() {
        #expect(SFTPMenus.items(.actions) == [
            .open, .copyToTarget, .rename, .delete, .refresh, .newFolder, .toggleHiddenFiles, .editPermissions, .selectAll, .close,
        ])
        #expect(!SFTPMenus.items(.row).contains(.close))
        #expect(SFTPMenus.items(.empty) == [.refresh, .newFolder, .toggleHiddenFiles, .selectAll])

        let none = SFTPMenus.State(selectionCount: 0, hasVisibleEntries: true, canCopyToTarget: true, showHidden: false)
        let enabled = BrowserAction.allCases.filter { SFTPMenus.isEnabled($0, none) }
        #expect(enabled == [.refresh, .newFolder, .toggleHiddenFiles, .selectAll, .close])

        let two = SFTPMenus.State(selectionCount: 2, hasVisibleEntries: true, canCopyToTarget: false, showHidden: true)
        #expect(SFTPMenus.isEnabled(.delete, two))
        #expect(!SFTPMenus.isEnabled(.rename, two))
        #expect(!SFTPMenus.isEnabled(.copyToTarget, two))
        #expect(SFTPMenus.title(.toggleHiddenFiles, showHidden: true) == "Hide Hidden Files")
        #expect(SFTPMenus.isDestructive(.delete) && SFTPMenus.isDestructive(.close) && !SFTPMenus.isDestructive(.open))
    }

    @Test func transferDirections() {
        #expect(SFTPTransferPlan.direction(sourceIsRemote: false, targetIsRemote: true) == .upload)
        #expect(SFTPTransferPlan.direction(sourceIsRemote: true, targetIsRemote: false) == .download)
        #expect(SFTPTransferPlan.direction(sourceIsRemote: true, targetIsRemote: true) == .remoteCopy)
        #expect(SFTPTransferPlan.direction(sourceIsRemote: false, targetIsRemote: false) == .localCopy)
    }

    @Test func paneChoice() {
        #expect(SFTPPaneChoice.target(left: .local, right: .empty) == .right)
        #expect(SFTPPaneChoice.target(left: .local, right: .remote) == .right)
        #expect(SFTPPaneChoice.target(left: .empty, right: .local) == .left)
        #expect(SFTPPaneChoice.target(left: .remote, right: .local) == .left)
        #expect(SFTPPaneChoice.target(left: .local, right: .local) == .right)
    }

    @Test func dragPayloadRoundTrip() {
        let payload = SFTPDragPayload(side: .right, paths: ["/srv/a b.txt", "/srv/dir"])
        #expect(SFTPDragPayload.decode(payload.encoded) == payload)
        #expect(SFTPDragPayload.decode("hello") == nil)
        #expect(SFTPDragPayload.decode(SFTPDragPayload.prefix + "left\n") == nil)
    }

    @Test func sortHeaders() {
        let byName = BrowserSort()
        #expect(SFTPSortHeader.toggled(byName, by: .name) == BrowserSort(key: .name, ascending: false))
        #expect(SFTPSortHeader.toggled(BrowserSort(key: .name, ascending: false), by: .size) == BrowserSort(key: .size, ascending: true))
    }

    @Test func filterHighlight() throws {
        let range = try #require(SFTPFilterText.match("LOG", in: "app.log"))
        #expect("app.log"[range] == "log")
        #expect(SFTPFilterText.match("  ", in: "x") == nil)
    }

    @Test func hostFilter() {
        let vault = VaultID.random()
        let hosts = [
            Host(vaultID: vault, address: "192.0.2.55", label: "web"),
            Host(vaultID: vault, address: "db.example.com"),
            Host(vaultID: vault, address: "198.51.100.4", label: "Backup"),
        ]
        #expect(SFTPHostList.filter(hosts, query: "").map(\.displayName) == ["Backup", "db.example.com", "web"])
        #expect(SFTPHostList.filter(hosts, query: "example").map(\.displayName) == ["db.example.com"])
        #expect(SFTPHostList.filter(hosts, query: "192.0").map(\.displayName) == ["web"])
    }

    @Test func conflictText() {
        let conflict = SFTPConflictInfo(name: "a.txt", direction: .upload, sourceSize: 3, existingSize: 4)
        #expect(SFTPConflictCopy.title(conflict) == "\u{201C}a.txt\u{201D} already exists")
        #expect(SFTPConflictCopy.message(conflict).contains("on the server"))
        let folders = SFTPConflictInfo(name: "d", direction: .download, sourceIsDirectory: true, existingIsDirectory: true)
        #expect(SFTPConflictCopy.message(folders).contains("merges"))
        #expect(SFTPConflictCopy.message(folders).contains("on this Mac"))
        var replaced = SFTPConflictInfo(name: "site", direction: .upload, existingIsDirectory: true, replacesOtherKind: true)
        #expect(SFTPConflictCopy.title(replaced) == "Replace the folder \u{201C}site\u{201D}?")
        #expect(SFTPConflictCopy.message(replaced).contains("deletes the folder and everything in it"))
        replaced = SFTPConflictInfo(name: "a", direction: .remoteCopy, stoppingLosesExisting: true)
        #expect(SFTPConflictCopy.message(replaced).contains("on the server"))
        #expect(SFTPConflictCopy.message(replaced).contains("the old file is lost"))
        #expect(SFTPConflictCopy.keepBothName("a.txt", existing: ["a.txt", "a 2.txt"]) == "a 3.txt")
        #expect(SFTPConflictCopy.keepBothName("dir", existing: ["dir"]) == "dir 2")
        #expect(SFTPConflictCopy.detail(size: 0, modified: nil, isDirectory: true) == "Folder \u{00B7} --")
    }
}
