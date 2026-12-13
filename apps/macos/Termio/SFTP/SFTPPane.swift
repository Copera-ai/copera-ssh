import Foundation
import Observation
import SFTPKit
import TermioCore

/// One of the two panes: empty, connecting (to a vault host) or browsing (Local, a fixture
/// folder, or a host over SFTP). Lives as long as the SFTP tab's workspace, so tab switches keep it.
@MainActor
@Observable
final class SFTPPane {
    enum Source: Equatable {
        case local
        /// Debug fixture: a local temp folder shown as if it were a source.
        case fixture(root: String)
        case host(Host)
    }

    enum Phase {
        case empty
        case connecting(SFTPConnector)
        case browsing(BrowserModel)
    }

    let side: SFTPSide
    private(set) var phase: Phase = .empty
    private(set) var source: Source?
    /// The host picker covers the pane (from the empty state or the pane title).
    var isPicking = false
    /// A pane-level message (unsupported drop, failed copy…), dismissed by the user.
    var notice: String?
    /// Inline rename in progress.
    var renamingID: String?
    var renameText = ""
    /// Shift-click range anchor.
    var anchor: String?
    var isFilterActive = false
    /// Debug: a row to highlight as right-clicked (context menu overlay).
    var contextRowID: String?
    private(set) var home: String?

    /// Frames in the SFTP tab's coordinate space, for menus opened by debug automation.
    @ObservationIgnored var actionsFrame: CGRect = .zero
    @ObservationIgnored var listFrame: CGRect = .zero
    @ObservationIgnored private(set) var remote: SFTPRemoteSession?
    @ObservationIgnored let transfers: SFTPTransferCenter

    init(side: SFTPSide, transfers: SFTPTransferCenter) {
        self.side = side
        self.transfers = transfers
    }

    var browser: BrowserModel? {
        if case let .browsing(browser) = phase { return browser }
        return nil
    }

    var connector: SFTPConnector? {
        if case let .connecting(connector) = phase { return connector }
        return nil
    }

    var isRemote: Bool { browser?.fileSystem.isRemote ?? false }
    var queue: TransferQueue? { remote?.queue }

    var kind: SFTPPaneKind {
        switch source {
        case .none: .empty
        case .local, .fixture: .local
        case .host: .remote
        }
    }

    var title: String {
        switch source {
        case .none: "Choose host"
        case .local: "Local"
        case let .fixture(root): "Fixture \u{2014} " + RemotePath.lastComponent(root)
        case let .host(host): host.displayName
        }
    }

    var symbol: String {
        switch source {
        case .host: "server.rack"
        case .fixture: "shippingbox.fill"
        default: "laptopcomputer"
        }
    }

    var host: Host? {
        if case let .host(host) = source { return host }
        return nil
    }

    // MARK: - Opening

    /// Local file system at `home` (the Mac's home by default).
    func openLocal(home: String = NSHomeDirectory(), fixture: Bool = false) async {
        await close()
        let browser = BrowserModel(fileSystem: LocalFileSystem(home: home))
        source = fixture ? .fixture(root: home) : .local
        self.home = home
        phase = .browsing(browser)
        await browser.load()
    }

    /// Connects to a vault host; the pane shows the connecting column until the listing is ready.
    func connect(to host: Host, services: AppServices) async {
        await close()
        let transfers = transfers
        let connector = SFTPConnector(host: host, services: services) { client in
            transfers.makeQueue(client: client)
        }
        source = .host(host)
        phase = .connecting(connector)
        connector.start { [weak self] session in self?.adopt(session) }
    }

    /// Retry after a failure, with the same connector (keeps its log toggle).
    func retry() {
        connector?.start { [weak self] session in self?.adopt(session) }
    }

    func continueWithUsername(_ name: String) async {
        guard let connector else { return }
        await connector.continueWithUsername(name) { [weak self] session in self?.adopt(session) }
        source = .host(connector.host)
    }

    private func adopt(_ session: SFTPRemoteSession) {
        guard case let .connecting(connector) = phase else {
            Task { [transfers] in await Self.end(session, transfers: transfers) }
            return
        }
        source = .host(connector.host)
        remote = session
        home = session.browser.path
        phase = .browsing(session.browser)
    }

    /// Ends the connection (no ssh process left) and empties the pane.
    func close() async {
        let phase = phase
        let session = remote
        self.phase = .empty
        source = nil
        remote = nil
        home = nil
        isPicking = false
        notice = nil
        renamingID = nil
        anchor = nil
        isFilterActive = false
        contextRowID = nil
        if case let .connecting(connector) = phase { await connector.cancel() }
        if let session { await Self.end(session, transfers: transfers) }
    }

    private static func end(_ session: SFTPRemoteSession, transfers: SFTPTransferCenter) async {
        await transfers.detach(session.queue)
        await session.client.close()
        await session.control.disconnect()
    }

    // MARK: - Selection and rename

    func click(_ entry: FileEntry, command: Bool, shift: Bool) {
        guard let browser else { return }
        let ordered = browser.visibleEntries.map(\.id)
        let result = SFTPSelection.click(
            entry.id, ordered: ordered, state: .init(selection: browser.selection, anchor: anchor), command: command, shift: shift
        )
        browser.selection = result.selection
        anchor = result.anchor
        if renamingID != nil, renamingID != entry.id { renamingID = nil }
    }

    func beginRename() {
        guard let browser, browser.selection.count == 1, let entry = browser.selectedEntries.first else { return }
        renameText = entry.name
        renamingID = entry.id
    }

    func commitRename() async {
        guard let browser, let id = renamingID, let entry = browser.entries.first(where: { $0.id == id }) else {
            renamingID = nil
            return
        }
        renamingID = nil
        await browser.rename(entry, to: renameText)
    }

    /// The pane's state for menu availability.
    func menuState(canCopyToTarget: Bool) -> SFTPMenus.State {
        SFTPMenus.State(
            selectionCount: browser?.selection.count ?? 0, hasVisibleEntries: !(browser?.visibleEntries.isEmpty ?? true),
            canCopyToTarget: canCopyToTarget, showHidden: browser?.showHidden ?? false
        )
    }

    /// The session ended under the pane (server gone, ssh killed): offer Reconnect.
    var isConnectionLost: Bool { browser?.lastError?.isConnectionLoss ?? false }

    /// Navigates to a typed path (`~`, relative and absolute forms).
    func commitTypedPath() async {
        guard let browser else { return }
        browser.editablePath = SFTPPathBar.resolve(browser.editablePath, current: browser.path, home: home)
        await browser.commitEditedPath()
    }
}
