import Foundation
@testable import SFTPKit
import Testing

@MainActor
struct BrowserModelTests {
    /// /home/user: alpha/ (t=300), beta.txt (10 B, t=100), Gamma.log (500 B, t=200), .hidden (t=50), zeta/ (t=10)
    func makeModel(remote: Bool = true) async -> (BrowserModel, MemoryFileSystem) {
        let fs = MemoryFileSystem(isRemote: remote)
        fs.addDirectory("/home/user/alpha", modified: 300)
        fs.addDirectory("/home/user/zeta", modified: 10)
        fs.addFile("/home/user/beta.txt", size: 10, modified: 100)
        fs.addFile("/home/user/Gamma.log", size: 500, modified: 200)
        fs.addFile("/home/user/.hidden", size: 1, modified: 50)
        fs.addFile("/home/user/alpha/inner.txt")
        let model = BrowserModel(fileSystem: fs)
        await model.load()
        return (model, fs)
    }

    func names(_ model: BrowserModel) -> [String] { model.visibleEntries.map(\.name) }

    @Test func loadsHomeAndHidesDotFiles() async {
        let (model, _) = await makeModel()
        #expect(model.path == "/home/user")
        #expect(names(model) == ["alpha", "zeta", "beta.txt", "Gamma.log"])
        #expect(model.lastError == nil)
    }

    @Test func sortByEachKeyFoldersFirst() async {
        let (model, _) = await makeModel()
        model.sort = BrowserSort(key: .name, ascending: false)
        #expect(names(model) == ["zeta", "alpha", "Gamma.log", "beta.txt"])
        model.sort = BrowserSort(key: .date, ascending: true)
        #expect(names(model) == ["zeta", "alpha", "beta.txt", "Gamma.log"])
        model.sort = BrowserSort(key: .date, ascending: false)
        #expect(names(model) == ["alpha", "zeta", "Gamma.log", "beta.txt"])
        model.sort = BrowserSort(key: .size, ascending: false)
        #expect(names(model) == ["alpha", "zeta", "Gamma.log", "beta.txt"])
        model.sort = BrowserSort(key: .size, ascending: true)
        #expect(names(model) == ["alpha", "zeta", "beta.txt", "Gamma.log"])
        model.sort = BrowserSort(key: .kind, ascending: true)
        #expect(names(model) == ["alpha", "zeta", "Gamma.log", "beta.txt"]) // log < txt
        model.sort = BrowserSort(key: .kind, ascending: false)
        #expect(names(model) == ["alpha", "zeta", "beta.txt", "Gamma.log"])
    }

    @Test func filterIsCaseInsensitive() async {
        let (model, _) = await makeModel()
        model.filterText = "GAM"
        #expect(names(model) == ["Gamma.log"])
        model.filterText = "  "
        #expect(names(model).count == 4)
    }

    @Test func toggleHiddenShowsAndDeselects() async {
        let (model, _) = await makeModel()
        model.toggleHiddenFiles()
        #expect(names(model).contains(".hidden"))
        model.selectAll()
        #expect(model.selection.contains("/home/user/.hidden"))
        model.toggleHiddenFiles()
        #expect(!model.selection.contains("/home/user/.hidden"))
        #expect(model.selection.count == 4)
    }

    @Test func breadcrumbs() async {
        let (model, _) = await makeModel()
        #expect(model.breadcrumbs == [
            Breadcrumb(name: "/", path: "/"),
            Breadcrumb(name: "home", path: "/home"),
            Breadcrumb(name: "user", path: "/home/user"),
        ])
    }

    @Test func editablePathCommit() async {
        let (model, _) = await makeModel()
        model.beginEditingPath()
        #expect(model.isEditingPath && model.editablePath == "/home/user")
        model.editablePath = "/nope"
        #expect(await model.commitEditedPath() == false)
        #expect(model.path == "/home/user")
        #expect(model.isEditingPath)
        #expect(model.lastError == .noSuchFile("/nope"))
        model.editablePath = "~/alpha/../alpha/"
        #expect(await model.commitEditedPath())
        #expect(model.path == "/home/user/alpha")
        #expect(!model.isEditingPath)
        #expect(model.lastError == nil)
        model.beginEditingPath()
        model.editablePath = "garbage"
        model.cancelEditingPath()
        #expect(!model.isEditingPath && model.editablePath == "/home/user/alpha")
    }

    @Test func historyBackForwardUp() async {
        let (model, _) = await makeModel()
        #expect(!model.canGoBack && !model.canGoForward)
        await model.navigate(to: "alpha")
        await model.goUp()
        await model.goUp()
        #expect(model.path == "/home")
        await model.goBack()
        #expect(model.path == "/home/user")
        await model.goBack()
        #expect(model.path == "/home/user/alpha")
        #expect(model.canGoForward)
        await model.goForward()
        #expect(model.path == "/home/user")
        await model.navigate(to: "/")
        #expect(!model.canGoForward)
        #expect(!model.canGoUp)
        await model.goBack()
        #expect(model.path == "/home/user")
    }

    @Test func openNavigatesOrReturnsFile() async throws {
        let (model, _) = await makeModel()
        let file = try #require(model.entries.first { $0.name == "beta.txt" })
        let dir = try #require(model.entries.first { $0.name == "alpha" })
        #expect(await model.open(file) == .file(file))
        #expect(await model.open(dir) == .navigated)
        #expect(names(model) == ["inner.txt"])
        #expect(model.selection.isEmpty)
    }

    @Test func enabledMatrix() async {
        let (model, _) = await makeModel()
        let single: Set<BrowserAction> = [.open, .rename, .editPermissions]
        let many: Set<BrowserAction> = [.copyToTarget, .delete]
        for action in BrowserAction.allCases {
            let none = model.isEnabled(action)
            #expect(none == !(single.contains(action) || many.contains(action)), "\(action) with none")
        }
        model.selection = ["/home/user/alpha"]
        for action in BrowserAction.allCases { #expect(model.isEnabled(action), "\(action) with one") }
        model.selectAll()
        #expect(model.selection.count == 4)
        for action in BrowserAction.allCases {
            #expect(model.isEnabled(action) == !single.contains(action), "\(action) with many")
        }
        model.filterText = "nothing matches"
        #expect(!model.isEnabled(.selectAll))
    }

    @Test func renameValidatesAndRenames() async throws {
        let (model, fs) = await makeModel()
        let entry = try #require(model.entries.first { $0.name == "beta.txt" })
        for bad in ["", "  ", "a/b", ".", ".."] {
            await model.rename(entry, to: bad)
            #expect(model.lastError != nil, "\(bad)")
        }
        #expect(fs.log.withLock { $0 }.isEmpty)
        await model.rename(entry, to: "renamed.txt")
        #expect(model.lastError == nil)
        #expect(fs.exists("/home/user/renamed.txt") && !fs.exists("/home/user/beta.txt"))
        #expect(model.selection == ["/home/user/renamed.txt"])
        #expect(names(model).contains("renamed.txt"))
        let renamed = try #require(model.entries.first { $0.name == "renamed.txt" })
        await model.rename(renamed, to: "Gamma.log")
        #expect(model.lastError == .failure("exists"))
    }

    @Test func deleteNeedsConfirmation() async {
        let (model, fs) = await makeModel()
        #expect(model.requestDelete() == nil)
        model.selection = ["/home/user/beta.txt"]
        #expect(model.requestDelete()?.title == "Delete \u{201C}beta.txt\u{201D}?")
        #expect(model.requestDelete()?.message == "This cannot be undone.")
        model.selection = ["/home/user/beta.txt", "/home/user/alpha"]
        guard let confirmation = model.requestDelete() else {
            Issue.record("expected a confirmation")
            return
        }
        #expect(confirmation.title == "Delete 2 items?")
        #expect(confirmation.message.hasPrefix("Folders"))
        #expect(fs.exists("/home/user/beta.txt"))
        await model.confirmDelete(confirmation)
        #expect(!fs.exists("/home/user/alpha/inner.txt") && !fs.exists("/home/user/beta.txt"))
        #expect(names(model) == ["zeta", "Gamma.log"])
        #expect(model.selection.isEmpty)
    }

    @Test func newFolderNaming() async {
        let (model, fs) = await makeModel()
        #expect(model.suggestedNewFolderName == "untitled folder")
        await model.newFolder(named: model.suggestedNewFolderName)
        #expect(fs.exists("/home/user/untitled folder"))
        #expect(model.selection == ["/home/user/untitled folder"])
        #expect(model.suggestedNewFolderName == "untitled folder 2")
        await model.newFolder(named: "untitled folder 2")
        #expect(model.suggestedNewFolderName == "untitled folder 3")
        await model.newFolder(named: "x/y")
        #expect(model.lastError != nil)
    }

    @Test func permissionsEditorAndApply() async throws {
        let (model, fs) = await makeModel()
        #expect(model.permissionsEditor() == nil)
        model.selection = ["/home/user/beta.txt"]
        var mode = try #require(model.permissionsEditor())
        #expect(mode.octal == "644")
        mode[.owner, .execute] = true
        mode[.others, .read] = false
        await model.applyPermissions(mode)
        #expect(fs.mode("/home/user/beta.txt") == FileMode.regular | 0o740)
        #expect(model.entries.first { $0.name == "beta.txt" }?.permissionsString == "-rwxr-----")
        #expect(model.selection == ["/home/user/beta.txt"])
    }

    @Test func refreshKeepsSurvivingSelection() async throws {
        let (model, fs) = await makeModel()
        model.selection = ["/home/user/beta.txt", "/home/user/Gamma.log"]
        let gamma = try #require(model.entries.first { $0.name == "Gamma.log" })
        try await fs.remove(gamma)
        fs.addFile("/home/user/new.bin")
        await model.refresh()
        #expect(model.selection == ["/home/user/beta.txt"])
        #expect(names(model).contains("new.bin"))
    }

    @Test func copySelectionMapsDirection() async throws {
        let (remote, _) = await makeModel(remote: true)
        let (local, _) = await makeModel(remote: false)
        await local.navigate(to: "alpha")
        let queue = TransferRecorder()
        remote.selection = ["/home/user/beta.txt", "/home/user/alpha"]
        let ids = try await remote.copySelection(to: local, queue: queue)
        #expect(ids.count == 2)
        let downloads = await queue.requests
        #expect(downloads == [
            TransferRequest(direction: .download, sourcePath: "/home/user/alpha", destinationDirectory: "/home/user/alpha"),
            TransferRequest(direction: .download, sourcePath: "/home/user/beta.txt", destinationDirectory: "/home/user/alpha"),
        ])
        local.selection = ["/home/user/alpha/inner.txt"]
        _ = try await local.copySelection(to: remote, queue: queue)
        #expect(await queue.requests.last == TransferRequest(
            direction: .upload, sourcePath: "/home/user/alpha/inner.txt", destinationDirectory: "/home/user"
        ))
        let (otherRemote, _) = await makeModel(remote: true)
        remote.selection = ["/home/user/beta.txt"]
        _ = try await remote.copySelection(to: otherRemote, queue: queue)
        #expect(await queue.requests.last?.direction == .remoteCopy)
        let (otherLocal, _) = await makeModel(remote: false)
        local.selection = ["/home/user/alpha/inner.txt"]
        _ = try await local.copySelection(to: otherLocal, queue: queue)
        let localCopy = await queue.requests.last
        #expect(localCopy?.direction == .localCopy && localCopy?.source == .local && localCopy?.destination == .local)
    }
}
