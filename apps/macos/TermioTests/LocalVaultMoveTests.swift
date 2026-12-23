import Foundation
import Synchronization
import SyncKit
import TermioCore
import Testing

final class MemoryJournalStore: MigrationJournalStore {
    private let journal = Mutex(MigrationJournal())
    func load() -> MigrationJournal { journal.withLock { $0 } }
    func save(_ journal: MigrationJournal) { self.journal.withLock { $0 = journal } }
    func clear() { journal.withLock { $0 = MigrationJournal() } }
}

private struct Injected: Error {}

/// An account whose server may be offline or refuse items. `local` is what this Mac shows of it.
actor FakeAccount: MoveDestination {
    let personal = Vault(id: .random(), name: "Personal", kind: .personal)
    let local: InMemoryVaultRepository
    private(set) var writes = 0
    private var queued: Set<ItemID> = []
    private var refused: Set<ItemID> = []
    private var accepted: Set<ItemID> = []
    /// Items as the server has them.
    private var server: [ItemID: VaultItem] = [:]
    var isOffline = false
    var refuses: Set<ItemID> = []
    var losesNextVault = false
    private var failsNextVault = false
    private var overtaking: [ItemID: VaultItem] = [:]
    private var standings: [VaultID: VaultStanding] = [:]
    private var isMute = false

    init() { local = InMemoryVaultRepository(vaults: [personal]) }

    func set(offline: Bool) { isOffline = offline }
    func set(refuses: Set<ItemID>) { self.refuses = refuses }
    func loseNextVault() { losesNextVault = true }
    func failNextVault() { failsNextVault = true }
    /// Whose a vault is cannot be read.
    func set(mute: Bool) { isMute = mute }
    func set(_ standing: VaultStanding, of vault: VaultID) { standings[vault] = standing }

    /// Someone shares a vault with this member.
    func receive(_ vault: Vault) async {
        await local.addVault(vault)
        standings[vault.id] = VaultStanding(isOwner: false, isShared: true, isUntouched: false)
    }

    func ownPersonalVault() -> Vault? { personal }

    func standing(of vault: VaultID) async throws -> VaultStanding {
        if isOffline || isMute { throw Injected() }
        let snapshot = try await local.snapshot(of: vault)
        return standings[vault] ?? VaultStanding(isOwner: true, isShared: false, isUntouched: snapshot.hosts.isEmpty && snapshot.groups.isEmpty)
    }

    /// Somebody else writes this item before the next round of sync reaches the server.
    func overtake(with item: VaultItem) { overtaking[item.id] = item }

    /// One round of sync.
    func sync() async throws {
        guard !isOffline else { return }
        for (id, item) in overtaking where queued.contains(id) {
            queued.remove(id)
            accepted.insert(id)
            server[id] = item
            try await local.save(item)
        }
        overtaking = [:]
        refused.formUnion(queued.intersection(refuses))
        let taken = queued.subtracting(refuses)
        accepted.formUnion(taken)
        queued = []
        for vault in await local.vaults() {
            let snapshot = try await local.snapshot(of: vault.id)
            for id in taken { server[id] = snapshot.item(id) ?? server[id] }
        }
    }

    func discard() async throws {
        try await forget(refused)
        refused = []
    }

    /// Shows what the server has again, if it has something.
    private func forget(_ unsent: Set<ItemID>) async throws {
        for vault in await local.vaults() { try await local.remove(Array(unsent.subtracting(accepted)), in: vault.id) }
        for id in unsent.intersection(accepted) { if let item = server[id] { try await local.save(item) } }
    }

    /// What a forced sign-out does to changes that were not sent.
    func forgetUnsent() async throws {
        try await forget(queued.union(refused))
        (queued, refused) = ([], [])
    }

    func isUpToDate(_: VaultID) -> Bool { !isOffline }

    func arrival(of ids: [ItemID], in vault: VaultID) async throws -> ArrivalReport {
        let snapshot = try await local.snapshot(of: vault)
        var report = ArrivalReport()
        report.refused = refused.intersection(ids)
        report.waiting = queued.intersection(ids).subtracting(refused)
        let unknown = Set(ids).subtracting(queued).subtracting(refused).subtracting(accepted)
        if isOffline { report.waiting.formUnion(unknown) } else { report.missing = unknown }
        for id in ids { report.versions[id] = snapshot.item(id).map(Self.version) }
        return report
    }

    private static func version(_ item: VaultItem) -> String { String(ItemDocument.encode(item).hashValue) }

    func add(_ item: VaultItem, over version: String?) async throws -> String? {
        guard try await local.snapshot(of: item.vaultID).item(item.id).map(Self.version) == version else { return nil }
        try await save(item)
        return try await local.snapshot(of: item.vaultID).item(item.id).map(Self.version)
    }

    func sendAgain(_ ids: Set<ItemID>, in _: VaultID) {
        refused.subtract(ids)
        queued.formUnion(ids)
    }

    func makeSharedVault(named name: String) async throws -> VaultID {
        if isOffline || failsNextVault {
            failsNextVault = false
            throw Injected()
        }
        let vault = Vault(id: .random(), name: name, kind: .shared)
        await local.addVault(vault)
        if losesNextVault {
            losesNextVault = false
            throw Injected()
        }
        return vault.id
    }

    func vaults() async -> [Vault] { await local.vaults() }
    func snapshot(of vault: VaultID) async throws -> VaultSnapshot { try await local.snapshot(of: vault) }
    func save(_ item: VaultItem) async throws {
        try await local.save(item)
        writes += 1
        queued.insert(item.id)
        refused.remove(item.id)
    }

    func remove(_ ids: [ItemID], in vault: VaultID) async throws { try await local.remove(ids, in: vault) }
    func transfer(_ request: TransferRequest) async throws -> [ItemID: ItemID] { try await local.transfer(request) }
    func addTag(_ tag: String, in vault: VaultID) async throws { try await local.addTag(tag, in: vault) }
    func renameTag(_ tag: String, to newName: String, in vault: VaultID) async throws { try await local.renameTag(tag, to: newName, in: vault) }
    func deleteTag(_ tag: String, in vault: VaultID) async throws { try await local.deleteTag(tag, in: vault) }
    func changes() async -> AsyncStream<VaultChange> { await local.changes() }
}

/// "Sign in to sync": the local store goes only once the server has everything.
@MainActor
@Suite struct LocalVaultMoveTests {
    /// Local: Personal (one host) and Team (a group with a host in it, tag "edge").
    private struct Mac {
        let local: LocalVaultRepository
        let journal = MemoryJournalStore()
        let personal: VaultID
        let host: Host
        let team = Vault(id: .random(), name: "Team", kind: .shared)
        let member: Host

        init() async throws {
            local = try LocalVaultRepository(directory: nil, keyStore: InMemoryLocalVaultKeyStore())
            personal = try #require(await local.vaults().first).id
            host = Host(vaultID: personal, address: "192.0.2.70", label: "web-1")
            try await local.save(.host(host))
            try await local.addVault(team)
            let group = HostGroup(vaultID: team.id, name: "Edge")
            member = Host(vaultID: team.id, address: "192.0.2.71", parentID: group.id, tags: ["edge"])
            try await local.save(.group(group))
            try await local.save(.host(member))
            journal.update { $0.awaitsSignIn = true }
        }

        /// What every launch of the app makes.
        @MainActor func move(to account: FakeAccount, as member: String = "a") -> LocalVaultMove {
            LocalVaultMove(from: local, to: account, member: member, journal: journal)
        }

        var isWiped: Bool { get async { await local.vaults().isEmpty } }
    }

    @Test func theLocalStoreGoesOnceTheServerHasEverything() async throws {
        let (mac, account) = (try await Mac(), FakeAccount())
        let move = mac.move(to: account)
        #expect(try await move.advance() == .waiting)
        #expect(await !mac.isWiped)
        try await account.sync()
        #expect(try await move.advance() == .finished(items: 3, vaults: 1))
        #expect(await mac.isWiped)
        #expect(mac.journal.load() == MigrationJournal())

        let shared = try #require(await account.vaults().first { $0.kind == .shared })
        let copied = try await account.snapshot(of: shared.id)
        #expect(shared.name == "Team" && copied.tags == ["edge"])
        #expect(copied.hosts[mac.member.id]?.parentID == mac.member.parentID)
        #expect(await account.writes == 3)
    }

    @Test func aRefusedItemKeepsTheLocalStoreUntilItIsAccepted() async throws {
        let (mac, account) = (try await Mac(), FakeAccount())
        await account.set(refuses: [mac.host.id])
        let move = mac.move(to: account)
        _ = try await move.advance()
        try await account.sync()
        #expect(try await move.advance() == .stopped(MoveProblem(names: ["web-1"])))
        #expect(await !mac.isWiped)

        // Discarding the change does not make the item arrive, nor copy it by itself.
        try await account.discard()
        #expect(try await move.advance() == .stopped(MoveProblem(names: ["web-1"])))
        #expect(await account.writes == 3)

        await account.set(refuses: [])
        #expect(try await move.retry() == .waiting)
        try await account.sync()
        #expect(try await move.advance() == .finished(items: 3, vaults: 1))
    }

    @Test func aRefusedItemIsSentAgain() async throws {
        let (mac, account) = (try await Mac(), FakeAccount())
        await account.set(refuses: [mac.host.id])
        let move = mac.move(to: account)
        _ = try await move.advance()
        try await account.sync()
        _ = try await move.advance()
        await account.set(refuses: [])
        #expect(try await move.retry() == .waiting)
        try await account.sync()
        #expect(try await move.advance() == .finished(items: 3, vaults: 1))
        #expect(await account.writes == 3)
    }

    @Test func anOfflineMoveGoesOnAfterARelaunch() async throws {
        let (mac, account) = (try await Mac(), FakeAccount())
        await account.set(offline: true)
        #expect(try await mac.move(to: account).advance() == .waiting)
        #expect(try await mac.move(to: account).advance() == .waiting)
        await account.set(offline: false)
        let move = mac.move(to: account)
        #expect(try await move.advance() == .waiting)
        #expect(await !mac.isWiped)
        try await account.sync()
        #expect(try await move.advance() == .finished(items: 3, vaults: 1))
        #expect(await account.writes == 3)
    }

    @Test func aForcedSignOutCopiesAgainWhatWasNotSent() async throws {
        let (mac, account) = (try await Mac(), FakeAccount())
        #expect(try await mac.move(to: account).advance() == .waiting)
        try await account.forgetUnsent()
        mac.journal.update { $0.cacheDeleted() }
        #expect(await !mac.isWiped)

        let move = mac.move(to: account)
        #expect(try await move.advance() == .waiting)
        try await account.sync()
        #expect(try await move.advance() == .finished(items: 3, vaults: 1))
        #expect(try await account.snapshot(of: account.personal.id).hosts[mac.host.id]?.label == "web-1")
        #expect(await account.vaults().count == 2)
    }

    @Test func anotherAccountGetsEverythingOnlyWhenItIsChosen() async throws {
        let (mac, first, second) = (try await Mac(), FakeAccount(), FakeAccount())
        _ = try await mac.move(to: first).advance()

        // Someone else signs in, with "Sign in to sync" or without.
        let move = mac.move(to: second, as: "b")
        for isChosen in [false, true] {
            mac.journal.update { $0.awaitsSignIn = isChosen }
            #expect(try await move.advance() == .stopped(MoveProblem(question: .ofAnotherAccount)))
        }
        #expect(await second.writes == 0)
        // The first account goes on where it was.
        try await first.sync()
        #expect(mac.journal.load().account == "a")

        #expect(try await move.moveHere() == .waiting)
        #expect(await second.writes == 3)
        try await second.sync()
        #expect(try await move.advance() == .finished(items: 3, vaults: 1))
    }

    @Test func anItemEditedOnThisMacGoesAgain() async throws {
        let (mac, account) = (try await Mac(), FakeAccount())
        await account.set(refuses: [mac.member.id])
        _ = try await mac.move(to: account).advance()
        try await account.sync()
        _ = try await mac.move(to: account).advance()
        var edited = mac.host
        edited.label = "web-2"
        try await mac.local.save(.host(edited))
        await account.set(refuses: [])

        let move = mac.move(to: account)
        _ = try await move.retry()
        try await account.sync()
        #expect(try await move.advance() == .finished(items: 3, vaults: 1))
        #expect(try await account.snapshot(of: account.personal.id).hosts.values.map(\.label) == ["web-2"])
    }

    @Test func whatHappensInTheAccountAfterTheArrivalStays() async throws {
        let (mac, account) = (try await Mac(), FakeAccount())
        let other = Host(vaultID: mac.personal, address: "192.0.2.72", label: "db-1")
        try await mac.local.save(.host(other))
        await account.set(refuses: [mac.member.id])
        _ = try await mac.move(to: account).advance()
        try await account.sync()
        _ = try await mac.move(to: account).advance()

        var edited = try #require(try await account.snapshot(of: account.personal.id).hosts[mac.host.id])
        edited.label = "Renamed"
        try await account.local.save(.host(edited))
        try await account.local.remove([other.id], in: account.personal.id)
        await account.set(refuses: [])
        let move = mac.move(to: account)
        _ = try await move.retry()
        try await account.sync()
        #expect(try await move.advance() == .finished(items: 4, vaults: 1))
        let personal = try await account.snapshot(of: account.personal.id)
        #expect(personal.hosts[mac.host.id]?.label == "Renamed" && personal.hosts[other.id] == nil)
    }

    @Test func aVaultMadeWithoutAnAnswerIsNotMadeTwice() async throws {
        let (mac, account) = (try await Mac(), FakeAccount())
        await account.loseNextVault()
        let first = try await mac.move(to: account).advance()
        #expect(first == .stopped(MoveProblem(names: ["Team"], reason: "Something went wrong. Try again.")))
        let move = mac.move(to: account)
        _ = try await move.advance()
        try await account.sync()
        #expect(try await move.advance() == .finished(items: 3, vaults: 1))
        #expect(await account.vaults().map(\.name) == ["Personal", "Team"])
    }

    /// The name of a vault does not tell whose it is.
    @Test func aVaultOfSomeoneElseWithTheSameNameGetsNothing() async throws {
        let (mac, account) = (try await Mac(), FakeAccount())
        await account.failNextVault()
        _ = try await mac.move(to: account).advance()
        let theirs = Vault(id: .random(), name: "Team", kind: .shared)
        await account.receive(theirs)

        let move = mac.move(to: account)
        _ = try await move.advance()
        try await account.sync()
        #expect(try await move.advance() == .finished(items: 3, vaults: 1))
        #expect(try await account.snapshot(of: theirs.id).hosts.isEmpty)
        let made = try #require(await account.vaults().first { $0.name == "Team" && $0.id != theirs.id })
        #expect(try await account.snapshot(of: made.id).hosts[mac.member.id] != nil)
    }

    /// Owner of it, shared with nobody, never written to: anything less gets a vault of its own.
    @Test(arguments: [
        VaultStanding(isOwner: true, isShared: true, isUntouched: true),
        VaultStanding(isOwner: true, isShared: false, isUntouched: false), nil,
    ]) func inDoubtANewVaultIsMade(_ standing: VaultStanding?) async throws {
        let (mac, account) = (try await Mac(), FakeAccount())
        await account.loseNextVault()
        _ = try await mac.move(to: account).advance()
        let first = try #require(await account.vaults().first { $0.name == "Team" })
        if let standing { await account.set(standing, of: first.id) } else { await account.set(mute: true) }
        let move = mac.move(to: account)
        _ = try await move.advance()
        await account.set(mute: false)
        _ = try await move.advance()
        try await account.sync()
        #expect(try await move.advance() == .finished(items: 3, vaults: 1))
        #expect(try await account.snapshot(of: first.id).hosts.isEmpty)
        #expect(await account.vaults().count == 3)
    }

    @Test(arguments: [true, false]) func aVaultThatIsSharedSinceGetsNothingUntilThePersonChooses(isNew: Bool) async throws {
        let (mac, account) = (try await Mac(), FakeAccount())
        let team = Vault(id: .random(), name: "Team", kind: .shared)
        await account.receive(team)
        mac.journal.update {
            $0.signedIn(as: "a")
            $0.vaults[mac.team.id] = .init(remote: team.id)
        }
        let move = mac.move(to: account)
        for _ in 0..<2 {
            #expect(try await move.advance() == .stopped(MoveProblem(names: ["Team"], question: .vaultChanged)))
            #expect(try await move.retry() == .stopped(MoveProblem(names: ["Team"], question: .vaultChanged)))
            try await account.sync()
        }
        let untouched = try await account.snapshot(of: team.id)
        #expect(untouched.hosts.isEmpty && untouched.groups.isEmpty && untouched.tags.isEmpty)
        #expect(await !mac.isWiped)

        _ = isNew ? try await move.useNewVaults() : try await move.continueThere()
        try await account.sync()
        #expect(try await move.advance() == .finished(items: 3, vaults: 1))
        #expect(try await account.snapshot(of: team.id).hosts.isEmpty == isNew)
        #expect(await account.vaults().count == (isNew ? 3 : 2))
    }

    @Test func aVaultThatCannotBeCheckedGetsNothing() async throws {
        let (mac, account) = (try await Mac(), FakeAccount())
        await account.set(mute: true)
        let move = mac.move(to: account)
        guard case let .stopped(problem) = try await move.advance() else { throw Injected() }
        #expect(problem.names == ["Team"] && problem.reason != nil && problem.question == nil)
        let made = try #require(await account.vaults().first { $0.name == "Team" })
        #expect(try await account.snapshot(of: made.id).hosts.isEmpty)
        await account.set(mute: false)
        _ = try await move.advance()
        try await account.sync()
        #expect(try await move.advance() == .finished(items: 3, vaults: 1))
    }

    /// Someone is signed in, and what is on this Mac was not chosen to go anywhere.
    @Test func whatIsLeftOnThisMacIsOfferedToTheAccount() async throws {
        let (mac, account) = (try await Mac(), FakeAccount())
        let theirs = Vault(id: .random(), name: "Team", kind: .shared)
        await account.receive(theirs)
        mac.journal.update {
            $0 = MigrationJournal()
            $0.vaults[mac.team.id] = .init(remote: theirs.id)
        }
        let move = mac.move(to: account)
        #expect(try await move.advance() == .stopped(MoveProblem(question: .ofUnknownAccount)))
        #expect(await account.writes == 0)

        #expect(try await move.moveHere() == .waiting)
        try await account.sync()
        #expect(try await move.advance() == .finished(items: 3, vaults: 1))
        #expect(try await account.snapshot(of: theirs.id).hosts.isEmpty)

        try await mac.local.wipe()
        #expect(try await mac.move(to: account).advance() == .nothing)
    }

    @Test func aTargetThatIsGoneStartsAgain() async throws {
        let (mac, account) = (try await Mac(), FakeAccount())
        mac.journal.update {
            $0.signedIn(as: "a")
            $0.vaults[mac.team.id] = .init(remote: .random())
            $0.vaults[mac.team.id]?.copied[mac.member.id] = "1"
            $0.vaults[mac.team.id]?.arrived[mac.member.id] = "1"
        }
        let move = mac.move(to: account)
        _ = try await move.advance()
        try await account.sync()
        #expect(try await move.advance() == .finished(items: 3, vaults: 1))
        let shared = try #require(await account.vaults().first { $0.kind == .shared })
        #expect(try await account.snapshot(of: shared.id).hosts[mac.member.id] != nil)
    }

    @Test func versionsChangeWithTheContentOnly() async throws {
        let mac = try await Mac()
        let before = try await mac.local.itemVersions(in: mac.personal)
        try await mac.local.save(.host(mac.host))
        #expect(try await mac.local.itemVersions(in: mac.personal) == before)
        var edited = mac.host
        edited.port = 2222
        try await mac.local.save(.host(edited))
        #expect(try await mac.local.itemVersions(in: mac.personal)[mac.host.id] != before[mac.host.id])
    }
}
