import Observation
import SwiftUI
import TermioCore

enum VaultSection: String, CaseIterable, Identifiable {
    case hosts
    case keychain
    case knownHosts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hosts: "Hosts"
        case .keychain: "Keychain"
        case .knownHosts: "Known Hosts"
        }
    }

    var symbol: String {
        switch self {
        case .hosts: "server.rack"
        case .keychain: "key.fill"
        case .knownHosts: "touchid"
        }
    }
}

/// What the right-hand details panel edits.
enum DetailsTarget: Hashable {
    case host(ItemID)
    case group(ItemID)
    /// Address-first creation: the host (with this pre-generated id) is saved when the first
    /// address is typed; the panel then becomes `.host(id)` without losing focus.
    case newHost(ItemID, parent: ItemID?)
    case newGroup(ItemID, parent: ItemID?)
    case key(ItemID)
    /// Keychain > New key (Phase 6 form).
    case newKey

    /// The item being edited, also for drafts.
    var itemID: ItemID? {
        switch self {
        case let .host(id), let .group(id), let .key(id), let .newHost(id, _), let .newGroup(id, _): id
        case .newKey: nil
        }
    }
}

/// Pickers and editors that replace the panel content and have a back arrow.
enum SubPanel: Hashable {
    case keyPicker
    case themePicker
    case newKey
}

enum GridMode: String {
    case grid
    case list
}

/// In-window dropdowns (drawn inside the window so they are part of window captures).
enum OverlayMenu: Equatable {
    case vaultSwitcher
    case tagFilter
    case newHostMenu
    case newKeyMenu
}

/// A confirmation modal: red primary action plus Cancel, optional middle action.
struct ConfirmRequest: Identifiable {
    struct ItemPreview {
        var symbol: String
        var fill: Color
        var title: String
        var subtitle: String?
    }

    let id = UUID()
    var title: String
    var message: String
    var item: ItemPreview?
    var confirmTitle = "Remove"
    var confirmKind: ButtonKind = .danger
    var secondaryTitle: String?
    var secondaryAction: (@MainActor () async -> Void)?
    var action: @MainActor () async -> Void
}

/// All UI state of the main window. Data lives in `VaultStore`; tabs in `SessionTabs`.
@MainActor
@Observable
final class AppModel {
    let store: VaultStore
    let tabs = SessionTabs()
    let seams: Seams

    var section: VaultSection = .hosts
    /// Current group in the hosts grid (nil = root, "All hosts").
    var location: ItemID?
    var search = ""
    var selection: ItemID?
    var details: DetailsTarget?
    var subPanels: [SubPanel] = []
    var sort: ItemSort = .newest
    var tagFilter: String?
    var gridMode: GridMode = .grid
    var overlay: OverlayMenu?
    var confirm: ConfirmRequest?
    /// Bumped to move keyboard focus to the search field (⌘K, returning to Vaults).
    var searchFocusRequest = 0
    /// Opens the Settings window (set by the window scene).
    @ObservationIgnored var openSettings: (() -> Void)?
    /// Debug hook: scroll the details panel to an anchor ("top" / "bottom").
    var panelScrollRequest: String?

    /// Transport, known hosts and preferences (nil in previews / placeholder seams).
    let services: AppServices?

    /// Account, sync and sharing (nil in previews).
    let account: AccountModel?

    /// Sharing modals (members, new shared vault, refused changes).
    let sharing = SharingUI()

    init(store: VaultStore, seams: Seams = .placeholders, services: AppServices? = nil, account: AccountModel? = nil) {
        self.store = store
        self.seams = seams
        self.services = services
        self.account = account
    }

    var snapshot: VaultSnapshot { store.snapshot }
    var isPanelOpen: Bool { details != nil }

    var listing: HostListing {
        HostQuery.listing(snapshot, location: location, search: search, tag: tagFilter, sort: sort)
    }

    /// The host or group a details target refers to, if it still exists.
    var detailsHost: Host? {
        if case let .host(id) = details { return snapshot.hosts[id] }
        return nil
    }

    var detailsGroup: HostGroup? {
        if case let .group(id) = details { return snapshot.groups[id] }
        return nil
    }

    func start() async {
        #if DEBUG
        if let account, account.localStore.seedsDemoData { await DebugSeed.populate(account.local) }
        #endif
        await store.start()
        await account?.start()
    }
}

/// The seams later phases plug into. Phase 4 ships placeholders.
struct Seams {
    /// Phase 5: terminal / connecting screen of a session tab.
    var sessionContent: any SessionContentProviding
    /// Phase 5: starts the SSH session for a tab.
    var connector: any SessionConnecting
    /// Phase 8: the SFTP tab.
    var sftpContent: any SFTPContentProviding
    /// Phase 6: New key form (paste / import / generate) and known_hosts import.
    var keyForms: any KeyFormProviding

    @MainActor static var placeholders: Seams {
        Seams(
            sessionContent: PlaceholderSessionContent(),
            connector: PlaceholderConnector(),
            sftpContent: PlaceholderSFTPContent(),
            keyForms: PlaceholderKeyForms()
        )
    }
}
