import Foundation
import SyncKit
import TermioCore

/// The account's vaults, as "Sign in to sync" needs them.
protocol MoveDestination: VaultRepository {
    /// The vault was pulled in this run, and the server is there.
    func isUpToDate(_ vault: VaultID) async -> Bool
    func arrival(of ids: [ItemID], in vault: VaultID) async throws -> ArrivalReport
    func sendAgain(_ ids: Set<ItemID>, in vault: VaultID) async throws
    /// Saves an item that is at `version` (nil: not there), and returns its new one. It gives way to what others write.
    func add(_ item: VaultItem, over version: String?) async throws -> String?
    func makeSharedVault(named name: String) async throws -> VaultID
    /// The personal vault of the member who is signed in: by its kind and its owner.
    func ownPersonalVault() async -> Vault?
    /// Asked from the server each time.
    func standing(of vault: VaultID) async throws -> VaultStanding
}

extension SyncedVaultRepository: MoveDestination {
    func isUpToDate(_ vault: VaultID) async -> Bool { status(of: vault)?.phase == .synced }

    func sendAgain(_ ids: Set<ItemID>, in vault: VaultID) async throws { try sendOrphanedChanges(of: vault, only: ids) }

    func makeSharedVault(named name: String) async throws -> VaultID { try await createSharedVault(name: name).id }

    func ownPersonalVault() async -> Vault? {
        vaults().first { $0.kind == .personal && info(of: $0.id)?.kind == .personal && role(in: $0.id) == .owner }
    }
}

/// Items of this Mac that did not reach the account.
struct MoveProblem: Equatable {
    /// Nothing more goes into the account until the person says so.
    enum Question: Equatable {
        /// Another account began the move.
        case ofAnotherAccount
        /// It is not known which account it was meant for.
        case ofUnknownAccount
        /// A vault that was made for the move is shared now, or belongs to someone else. `names`: those vaults.
        case vaultChanged
    }

    /// As they are called in the vault list, in the order of the vaults on this Mac.
    var names: [String] = []
    /// Why, when it is not one of the refused changes the vault shows.
    var reason: String?
    var question: Question?
}

/// Moves the vaults on this Mac into the account that signed in. The originals are deleted only once
/// the server has every item in its current version: until then ``advance()`` is asked again after
/// each sync and at every launch. It only reads the local vaults before that.
@MainActor
final class LocalVaultMove {
    enum Outcome: Equatable {
        /// Nothing is to be moved into this account.
        case nothing
        /// On its way, or offline.
        case waiting
        case stopped(MoveProblem)
        /// The local store is gone. `vaults`: the shared ones among them.
        /// `copies`: items the account had another version of. It has both now.
        case finished(items: Int, vaults: Int, copies: Int = 0)
    }

    private let local: any LocalVaults
    private let account: any MoveDestination
    private let member: String
    private let store: any MigrationJournalStore
    /// What was copied in this run of the app: when it is missing afterwards, someone discarded it.
    private var copiedNow: [ItemID: String] = [:]
    private var tagsNow: [VaultID: Set<String>] = [:]
    /// Why something could not be saved or made. Tried again when the person asks, or at the next launch.
    private var failures: [ItemID: String] = [:]
    private var vaultFailures: [VaultID: String] = [:]
    /// Vaults this run made: only this Mac wrote to them.
    private var made: Set<VaultID> = []
    /// Local vaults whose target may be written to in this pass, and those a person said so of.
    private var cleared: Set<VaultID> = []
    private var confirmed: Set<VaultID> = []
    /// Local vaults whose target is not only this member's any more.
    private var changed: Set<VaultID> = []

    init(from local: any LocalVaults, to account: any MoveDestination, member: String, journal: any MigrationJournalStore) {
        self.local = local
        self.account = account
        self.member = member
        store = journal
    }

    /// Copies what is not in the account yet, and deletes the local store if everything arrived.
    func advance() async throws -> Outcome { try await run(isRetry: false) }

    /// "Try again": also sends what was refused, and copies what was discarded.
    func retry() async throws -> Outcome {
        copiedNow = [:]
        tagsNow = [:]
        failures = [:]
        vaultFailures = [:]
        return try await run(isRetry: true)
    }

    /// "Use a new vault": the rest, and what is there already, goes into one made now.
    func useNewVaults() async throws -> Outcome {
        for source in changed { store.update { $0.vaults[source] = nil } }
        return try await retry()
    }

    /// "Continue there": into the vault as it is shared now.
    func continueThere() async throws -> Outcome {
        confirmed.formUnion(changed)
        return try await retry()
    }

    /// "Move them here": into this account, whichever one began.
    func moveHere() async throws -> Outcome {
        store.update { $0.moveHere(to: member) }
        return try await retry()
    }

    private func run(isRetry: Bool) async throws -> Outcome {
        store.update { $0.signedIn(as: member) }
        let journal = store.load()
        guard journal.account == member else {
            guard await LocalVaultMigration.hasContent(local) else { return .nothing }
            return .stopped(MoveProblem(question: journal.account == nil ? .ofUnknownAccount : .ofAnotherAccount))
        }
        guard let personal = await account.ownPersonalVault() else { return .waiting }
        (cleared, changed) = ([], [])
        var problem = MoveProblem()
        var changedNames: [String] = []
        var isWaiting = false
        var (items, vaults) = (0, 0)
        for source in await local.vaults() {
            let content = try await Content(source, in: local)
            items += content.versions.count
            if source.kind != .personal { vaults += 1 }
            if isDone(content) { continue }
            guard let target = await target(for: source, personal: personal) else {
                if let reason = vaultFailures[source.id] {
                    problem.names += [source.name]
                    problem.reason = problem.reason ?? reason
                } else {
                    isWaiting = true
                }
                continue
            }
            if source.kind == .personal { cleared.insert(source.id) }
            let left = try await moveIfAllowed(content, into: target, personal: personal.id, isRetry: isRetry)
            if changed.contains(source.id) { changedNames.append(source.name) }
            problem.names += left.names
            problem.reason = problem.reason ?? left.reason
            if left.isWaiting { isWaiting = true }
            if left.names.isEmpty, !left.isWaiting, !changed.contains(source.id) { store.update { $0.vaults[source.id]?.isComplete = true } }
        }
        if !changedNames.isEmpty { return .stopped(MoveProblem(names: changedNames, question: .vaultChanged)) }
        if !problem.names.isEmpty { return .stopped(problem) }
        if isWaiting { return .waiting }
        let copies = store.load().vaults.values.reduce(0) { $0 + $1.copies.count }
        try await local.wipe()
        store.clear()
        return .finished(items: items, vaults: vaults, copies: copies)
    }

    // MARK: One vault

    private struct Content {
        let vault: Vault
        let snapshot: VaultSnapshot
        /// Of the items that move, without the tag list.
        let versions: [ItemID: String]

        init(_ vault: Vault, in local: any LocalVaults) async throws {
            self.vault = vault
            snapshot = try await local.snapshot(of: vault.id)
            let moved = Set(LocalVaultMigration.items(from: snapshot, into: vault.id).map(\.id))
            versions = try await local.itemVersions(in: vault.id).filter { moved.contains($0.key) }
        }
    }

    private struct Left {
        var names: [String] = []
        var reason: String?
        var isWaiting = false
    }

    private func entry(_ vault: VaultID) -> MigrationJournal.Entry? { store.load().vaults[vault] }

    /// Everything arrived before, and nothing was edited on this Mac since. That the vault or an item
    /// was deleted in the account after that changes nothing.
    private func isDone(_ content: Content) -> Bool {
        guard let entry = entry(content.vault.id), entry.isComplete else { return false }
        return entry.tags.isSuperset(of: content.snapshot.tags)
            && content.versions.allSatisfy { entry.arrived[$0.key] == $0.value }
    }

    /// nil: not known yet, or it could not be made (``vaultFailures``). Another target than before
    /// starts empty.
    private func target(for source: Vault, personal: Vault) async -> VaultID? {
        if source.kind == .personal {
            if entry(source.id)?.remote != personal.id { store.update { $0.vaults[source.id] = .init(remote: personal.id) } }
            return personal.id
        }
        let known = await account.vaults()
        if let remote = entry(source.id)?.remote, known.contains(where: { $0.id == remote }) { return remote }
        // Only the server can tell that it is not there.
        guard await account.isUpToDate(personal.id), vaultFailures[source.id] == nil else { return nil }
        if entry(source.id)?.remote == nil, let before = entry(source.id)?.knownBeforeCreate {
            if let made = await vaultMade(for: source, among: known.filter { !before.contains($0.id) }) {
                store.update { $0.vaults[source.id] = .init(remote: made) }
                return made
            }
        }
        store.update { $0.vaults[source.id] = .init(knownBeforeCreate: known.map(\.id)) }
        do {
            let new = try await account.makeSharedVault(named: source.name)
            made.insert(new)
            store.update { $0.vaults[source.id] = .init(remote: new) }
            return new
        } catch {
            vaultFailures[source.id] = AccountCopy.describe(error)
            return nil
        }
    }

    /// The vault of a creation whose answer never came. A name proves nothing, anybody can share a vault
    /// of that name: it has to be this member's, shared with nobody and never written to. In doubt nil:
    /// one more empty vault does no harm.
    private func vaultMade(for source: Vault, among fresh: [Vault]) async -> VaultID? {
        var own: [VaultID] = []
        for vault in fresh where vault.kind != .personal && vault.name == source.name {
            guard let standing = try? await account.standing(of: vault.id) else { return nil }
            if standing.isOwner, !standing.isShared, standing.isUntouched { own.append(vault.id) }
        }
        return own.count == 1 ? own.first : nil
    }

    private enum Hold: Error {
        case vaultChanged
        /// The server did not say whose the vault is.
        case unknown(any Error)
    }

    /// Before the first write of a pass: the target is still this member's, and nobody else sees it.
    private func clear(_ target: VaultID, for source: VaultID) async throws {
        guard !cleared.contains(source), !confirmed.contains(source) else { return }
        let standing: VaultStanding
        do { standing = try await account.standing(of: target) } catch { throw Hold.unknown(error) }
        guard standing.isOwner, !standing.isShared else { throw Hold.vaultChanged }
        cleared.insert(source)
    }

    private func moveIfAllowed(_ content: Content, into target: VaultID, personal: VaultID, isRetry: Bool) async throws -> Left {
        var left = Left()
        do {
            return try await move(content, into: target, isRetry: isRetry)
        } catch Hold.vaultChanged {
            changed.insert(content.vault.id)
        } catch let Hold.unknown(error) {
            if await account.isUpToDate(personal) {
                (left.names, left.reason) = ([content.vault.name], AccountCopy.describe(error))
            } else {
                left.isWaiting = true
            }
        }
        return left
    }

    private func move(_ content: Content, into target: VaultID, isRetry: Bool, isSecond: Bool = false) async throws -> Left {
        let source = content.vault.id
        let items = LocalVaultMigration.items(from: content.snapshot, into: target)
        let before = try await account.arrival(of: ids(of: items, from: source), in: target)
        if isRetry, !before.refused.isEmpty {
            try await clear(target, for: source)
            try await account.sendAgain(before.refused, in: target)
        }
        var there = try await account.snapshot(of: target)
        for item in items {
            guard let version = content.versions[item.id], let entry = entry(source), entry.arrived[item.id] != version else { continue }
            guard failures[item.id] == nil, needsCopy(item, version, entry, there: there, before: before, isRetry: isRetry) else { continue }
            switch place(of: item, in: target, entry: entry, there: there, before: before) {
            case .unknown: continue
            case let .isThere(shown): store.update { $0.vaults[source]?.wrote(item.id, version, as: shown) }
            case .staysAsItIs: store.update { $0.vaults[source]?.arrived[item.id] = version }
            case let .free(shown): try await add(item, version, over: shown, into: target, from: source)
            case .taken:
                // Before it is saved: a quit in between does not make another one.
                store.update { $0.vaults[source]?.copies[item.id] = .random() }
                try await add(item, version, over: nil, into: target, from: source)
            }
        }
        var left = Left()
        try await moveTags(content.snapshot.tags, from: source, into: target, there: there.tags, left: &left)
        there = try await account.snapshot(of: target)
        let isOvertaken = try await check(content, items, in: target, there: there, left: &left)
        guard isOvertaken, !isSecond else { return left }
        return try await move(content, into: target, isRetry: false, isSecond: true)
    }

    private func needsCopy( // swiftlint:disable:this function_parameter_count
        _ item: VaultItem, _ version: String, _ entry: MigrationJournal.Entry, there: VaultSnapshot, before: ArrivalReport, isRetry: Bool
    ) -> Bool {
        guard entry.copied[item.id] == version else { return true }
        let id = entry.id(of: item)
        // Refused and then discarded: the server may still have the version before.
        let isDiscarded = entry.refused.contains(item.id) && !before.contains(id) && !isSame(item, as: there.item(id), entry)
        return (before.missing.contains(id) || (isRetry && isDiscarded)) && copiedNow[item.id] != version
    }

    private func add(_ item: VaultItem, _ version: String, over shown: String?, into target: VaultID, from source: VaultID) async throws {
        try await clear(target, for: source)
        do {
            // nil: it was changed in the account just now. The next pass looks at it again.
            guard let added = try await account.add(item.placed(by: entry(source)?.copies ?? [:]), over: shown) else { return }
            copiedNow[item.id] = version
            store.update { $0.vaults[source]?.wrote(item.id, version, as: added) }
        } catch {
            failures[item.id] = AccountCopy.describe(error)
        }
    }

    /// With the version the account shows under its id.
    private enum Place {
        /// Nothing is under its id, or exactly what this move put there before.
        case free(String?)
        case isThere(String?)
        /// Something else is under its id: it goes next to it, under a new one.
        case taken
        /// What the account has there counts, and nothing is added.
        case staysAsItIs
        /// Only once the vault was pulled.
        case unknown
    }

    /// What the account has is never replaced, unless it is what this move wrote.
    private func place(
        of item: VaultItem, in target: VaultID, entry: MigrationJournal.Entry, there: VaultSnapshot, before: ArrivalReport
    ) -> Place {
        let id = entry.id(of: item)
        let shown = before.versions[id]
        if let shown, entry.written[item.id]?.contains(shown) == true { return .free(shown) }
        if shown == nil, there.item(id) == nil {
            if entry.arrived[item.id] == nil, made.contains(target) { return .free(nil) }
            if before.contains(id) { return before.missing.contains(id) ? .free(nil) : .unknown }
        }
        if isSame(item, as: there.item(id), entry) { return .isThere(shown) }
        // A host key that was replaced or removed in the account must not be trusted again.
        if case .knownHost = item { return .staysAsItIs }
        return .taken // Changed, deleted or unreadable there.
    }

    /// Also when it still refers to what has a copy now.
    private func isSame(_ item: VaultItem, as there: VaultItem?, _ entry: MigrationJournal.Entry) -> Bool {
        guard let there else { return false }
        let content = there.content
        let placed = item.placed(by: entry.copies)
        return placed.id == there.id && (item.content == content || placed.content == content)
    }

    /// Their ids in the account.
    private func ids(of items: [VaultItem], from source: VaultID) -> [ItemID] {
        items.map { entry(source)?.id(of: $0) ?? $0.id }
    }

    private func moveTags(_ tags: [String], from source: VaultID, into target: VaultID, there: [String], left: inout Left) async throws {
        for tag in tags {
            guard entry(source)?.tags.contains(tag) == false, !there.contains(tag) else {
                store.update { $0.vaults[source]?.tags.insert(tag) }
                continue
            }
            guard tagsNow[source]?.insert(tag).inserted ?? true else {
                left.names.append("#" + tag)
                continue
            }
            tagsNow[source, default: []].insert(tag)
            try await clear(target, for: source)
            do {
                try await account.addTag(tag, in: target)
                store.update { $0.vaults[source]?.tags.insert(tag) }
            } catch {
                left.names.append("#" + tag)
                left.reason = AccountCopy.describe(error)
            }
        }
    }

    /// True when the account has something else under the id of an item that was copied: somebody was faster, or the
    /// copy was lost before it was sent and an earlier one is there.
    private func check(
        _ content: Content, _ items: [VaultItem], in target: VaultID, there: VaultSnapshot, left: inout Left
    ) async throws -> Bool {
        var isOvertaken = false
        let source = content.vault.id
        let ids = ids(of: items, from: source)
        let report = try await account.arrival(of: ids, in: target)
        for item in items {
            guard let version = content.versions[item.id], let entry = entry(source), entry.arrived[item.id] != version else { continue }
            let id = entry.id(of: item)
            let isAsWritten = isSame(item, as: there.item(id), entry)
            if let failure = failures[item.id] {
                left.names.append(LocalVaultMigration.name(of: item))
                left.reason = left.reason ?? failure
            } else if entry.copied[item.id] != version {
                left.isWaiting = true
            } else if report.refused.contains(id) {
                store.update { $0.vaults[source]?.refused.insert(item.id) }
                left.names.append(LocalVaultMigration.name(of: item))
            } else if report.waiting.contains(id) {
                left.isWaiting = true
            } else if report.missing.contains(id) || (entry.refused.contains(item.id) && !isAsWritten) {
                left.names.append(LocalVaultMigration.name(of: item))
            } else if !isAsWritten, report.versions[id] == nil || report.versions[id] != entry.lastWritten[item.id] {
                store.update { $0.vaults[source]?.copied[item.id] = nil }
                left.isWaiting = true
                isOvertaken = true
            } else {
                store.update {
                    $0.vaults[source]?.arrived[item.id] = version
                    $0.vaults[source]?.refused.remove(item.id)
                }
            }
        }
        // The rest of the report is the vault's tag list.
        if !content.snapshot.tags.isEmpty {
            if !report.refused.isSubset(of: ids) { left.names.append("Tags") }
            if !report.waiting.isSubset(of: ids) { left.isWaiting = true }
        }
        return isOvertaken
    }
}

extension ArrivalReport {
    func contains(_ id: ItemID) -> Bool { waiting.contains(id) || refused.contains(id) || missing.contains(id) }
}

extension VaultItem {
    /// What an item says, as it is stored: unset fields do not count, and neither do its dates, which are this Mac's own.
    fileprivate var content: [String: JSONValue] {
        var document = ItemDocument.encode(self)
        if case .knownHost = self { document["addedAt"] = nil }
        return document
    }

    /// Under the id it has in the account, with its group and key there. One that went next to another version says so.
    fileprivate func placed(by copies: [ItemID: ItemID]) -> VaultItem {
        func moved(_ id: ItemID) -> ItemID { copies[id] ?? id }
        let suffix = copies[id] == nil ? "" : " (from this Mac)"
        switch self {
        case var .host(item):
            (item.id, item.parentID, item.keyID) = (moved(item.id), item.parentID.map(moved), item.keyID.map(moved))
            if !suffix.isEmpty { item.label = (item.label.nonBlank ?? item.address) + suffix }
            return .host(item)
        case var .group(item):
            (item.id, item.parentID, item.keyID) = (moved(item.id), item.parentID.map(moved), item.keyID.map(moved))
            item.name += suffix
            return .group(item)
        case var .key(item):
            item.id = moved(item.id)
            item.label += suffix
            return .key(item)
        case var .knownHost(item):
            item.id = moved(item.id)
            return .knownHost(item)
        case let .unknown(id, vaultID, document): return .unknown(id: moved(id), vaultID: vaultID, document: document)
        }
    }
}
