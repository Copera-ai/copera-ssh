import Foundation
import SyncKit
import TermioCore
import Testing

/// "Move them here" into an account that has some of the items already, under the same ids.
@MainActor
@Suite struct MoveBesideTests {
    private let account = FakeAccount()
    private let local: LocalVaultRepository
    private let source: VaultID
    private let journal = MemoryJournalStore()
    private var move: LocalVaultMove { LocalVaultMove(from: local, to: account, member: "a", journal: journal) }

    init() async throws {
        local = try LocalVaultRepository(directory: nil, keyStore: InMemoryLocalVaultKeyStore())
        source = try #require(await local.vaults().first).id
    }

    /// In both places as it is here; `change` is what happened to it in the account.
    private func add(_ item: VaultItem, change: (inout VaultItem) -> Void = { _ in }) async throws {
        try await local.save(item)
        let snapshot = try await local.snapshot(of: source)
        var there = try #require(LocalVaultMigration.items(from: snapshot, into: account.personal.id).first { $0.id == item.id })
        change(&there)
        try await account.save(there)
        try await account.sync()
    }

    private func moveAll() async throws -> (LocalVaultMove.Outcome, VaultSnapshot) {
        let move = move
        var outcome = try await move.moveHere()
        try await account.sync()
        if outcome == .waiting { outcome = try await move.advance() }
        return (outcome, try await account.snapshot(of: account.personal.id))
    }

    @Test func anotherVersionInTheAccountStaysAndThisOneIsAdded() async throws {
        var host = Host(vaultID: source, address: "192.0.2.80", label: "web")
        host.password = "here"
        try await add(.host(host)) { if case var .host(there) = $0 { there.password = "there"; $0 = .host(there) } }
        let (outcome, personal) = try await moveAll()
        #expect(outcome == .finished(items: 1, vaults: 0, copies: 1))
        #expect(personal.hosts[host.id]?.password == "there")
        let copy = try #require(personal.hosts.values.first { $0.id != host.id })
        #expect(personal.hosts.count == 2 && copy.password == "here" && copy.label == "web (from this Mac)")
    }

    /// Deleted in the account: it comes back as an item of its own, which can be deleted again.
    @Test func whatWasDeletedInTheAccountIsAddedAgain() async throws {
        let host = Host(vaultID: source, address: "192.0.2.87")
        try await add(.host(host))
        try await account.local.remove([host.id], in: account.personal.id)
        let (outcome, personal) = try await moveAll()
        #expect(outcome == .finished(items: 1, vaults: 0, copies: 1))
        #expect(personal.hosts.values.map(\.label) == ["192.0.2.87 (from this Mac)"] && personal.hosts[host.id] == nil)
    }

    @Test func anItemWrittenBySomeoneElseMeanwhileStaysAsTheyWroteIt() async throws {
        let host = Host(vaultID: source, address: "192.0.2.88", label: "here")
        try await local.save(.host(host))
        let move = move
        #expect(try await move.moveHere() == .waiting)
        var theirs = host
        (theirs.vaultID, theirs.label) = (account.personal.id, "there")
        await account.overtake(with: .host(theirs))
        try await account.sync()
        #expect(try await move.advance() == .waiting)
        try await account.sync()
        #expect(try await move.advance() == .finished(items: 1, vaults: 0, copies: 1))
        let personal = try await account.snapshot(of: account.personal.id)
        #expect(Set(personal.hosts.values.map(\.label)) == ["there", "here (from this Mac)"])
    }

    enum Loss: CaseIterable { case signOut, anotherMember, deletedCache, discard }

    /// The server has the item as it was before the edit, and the edit never got there.
    @Test(arguments: Loss.allCases, [false, true]) func aLaterEditIsNotTakenForTheVersionBefore(_ loss: Loss, isSeen: Bool) async throws {
        var host = Host(vaultID: source, address: "192.0.2.91", label: "one")
        let other = Host(vaultID: source, address: "192.0.2.92")
        try await local.save(.host(host))
        try await local.save(.host(other))
        await account.set(refuses: [other.id])
        _ = try await move.moveHere()
        try await account.sync()
        _ = try await move.advance()

        host.label = "two"
        try await local.save(.host(host))
        await account.set(refuses: [host.id])
        _ = try await move.retry()
        try await account.sync()
        if isSeen { _ = try await move.advance() }
        switch loss {
        case .discard: try await account.discard()
        case .deletedCache: try await account.forgetUnsent()
        case .signOut, .anotherMember:
            try await account.forgetUnsent()
            journal.update { $0.cacheDeleted() }
            if loss == .anotherMember {
                let there = LocalVaultMove(from: local, to: FakeAccount(), member: "b", journal: journal)
                #expect(try await there.advance() == .stopped(MoveProblem(question: .ofAnotherAccount)))
            }
        }
        await account.set(refuses: [])

        let move = move
        var outcome = try await move.advance()
        for _ in 0..<3 {
            if case .finished = outcome { break }
            #expect(await !local.vaults().isEmpty)
            if case .stopped = outcome { _ = try await move.retry() }
            try await account.sync()
            outcome = try await move.advance()
        }
        #expect(outcome == .finished(items: 2, vaults: 0))
        #expect(try await account.snapshot(of: account.personal.id).hosts[host.id]?.label == "two")
    }

    /// Edited on this Mac before the move ended: only what the move itself wrote may be replaced.
    @Test(arguments: [false, true]) func anEditOnThisMacReplacesOnlyWhatTheMoveWrote(isChangedThere: Bool) async throws {
        var host = Host(vaultID: source, address: "192.0.2.89", label: "one")
        try await local.save(.host(host))
        let other = Host(vaultID: source, address: "192.0.2.90")
        try await local.save(.host(other))
        await account.set(refuses: [other.id])
        _ = try await move.moveHere()
        try await account.sync()
        _ = try await move.advance()
        if isChangedThere {
            var there = try #require(try await account.snapshot(of: account.personal.id).hosts[host.id])
            there.username = "ops"
            try await account.local.save(.host(there))
        }
        host.label = "two"
        try await local.save(.host(host))
        await account.set(refuses: [])
        let move = move
        _ = try await move.retry()
        try await account.sync()
        #expect(try await move.advance() == .finished(items: 2, vaults: 0, copies: isChangedThere ? 1 : 0))
        let labels = try await account.snapshot(of: account.personal.id).hosts.values.compactMap(\.label)
        #expect(Set(labels) == (isChangedThere ? ["one", "two (from this Mac)"] : ["two"]))
    }

    @Test func whatIsTheSameIsNotSavedAgain() async throws {
        try await add(.host(Host(vaultID: source, address: "192.0.2.80", label: "", tags: ["edge"])))
        let writes = await account.writes
        let (outcome, personal) = try await moveAll()
        #expect(outcome == .finished(items: 1, vaults: 0) && personal.hosts.count == 1)
        #expect(await account.writes == writes)
    }

    /// The group and the key were changed in the account, one host is the same there and one is only here.
    @Test func aHostGoesWithTheGroupAndTheKeyOfThisMac() async throws {
        let key = KeyItem(vaultID: source, label: "deploy", keyType: "ssh-ed25519", privateKey: "here", publicKey: "AAAA")
        let group = HostGroup(vaultID: source, name: "Edge", keyID: key.id)
        let inner = HostGroup(vaultID: source, name: "Inner", parentID: group.id)
        let same = Host(vaultID: source, address: "192.0.2.81", parentID: group.id)
        try await add(.key(key)) { if case var .key(there) = $0 { there.privateKey = "there"; $0 = .key(there) } }
        try await add(.group(group)) { if case var .group(there) = $0 { there.name = "Renamed"; $0 = .group(there) } }
        try await add(.host(same))
        let new = Host(vaultID: source, address: "192.0.2.82", keyID: key.id, parentID: inner.id)
        try await local.save(.group(inner))
        try await local.save(.host(new))

        let (outcome, personal) = try await moveAll()
        #expect(outcome == .finished(items: 5, vaults: 0, copies: 2))
        #expect(personal.keys[key.id]?.privateKey == "there" && personal.groups[group.id]?.name == "Renamed")
        #expect(personal.hosts.count == 2 && personal.hosts[same.id]?.parentID == group.id)
        let copy = try #require(personal.groups.values.first { $0.name == "Edge (from this Mac)" })
        #expect(personal.groups[inner.id]?.parentID == copy.id)
        let host = try #require(personal.hosts[new.id])
        #expect(host.parentID == inner.id)
        let ownKey = try #require(host.keyID.flatMap { personal.keys[$0] })
        #expect(ownKey.privateKey == "here" && ownKey.label == "deploy (from this Mac)" && copy.keyID == ownKey.id)
    }

    @Test func aHostKeyThatTheAccountReplacedOrRemovedIsNotTrustedAgain() async throws {
        let known = ["192.0.2.83", "192.0.2.84"].map {
            KnownHost(vaultID: source, hostPattern: $0, keyType: "ssh-ed25519", publicKey: "OLD")
        }
        try await add(.knownHost(known[0])) { if case var .knownHost(there) = $0 { there.publicKey = "NEW"; $0 = .knownHost(there) } }
        try await add(.knownHost(known[1]))
        try await account.local.remove([known[1].id], in: account.personal.id)
        let (outcome, personal) = try await moveAll()
        #expect(outcome == .finished(items: 2, vaults: 0))
        #expect(personal.knownHosts.values.map(\.publicKey) == ["NEW"])
    }

    /// Until the vault was pulled nobody knows what is there.
    @Test func nothingIsSavedBeforeTheVaultIsKnown() async throws {
        try await local.save(.host(Host(vaultID: source, address: "192.0.2.85")))
        await account.set(offline: true)
        let move = move
        #expect(try await move.moveHere() == .waiting)
        #expect(await account.writes == 0)
        await account.set(offline: false)
        #expect(try await move.advance() == .waiting)
        try await account.sync()
        #expect(try await move.advance() == .finished(items: 1, vaults: 0))
    }

    /// The app quits between the two passes: the copy is not made twice.
    @Test func aCopyIsMadeOnce() async throws {
        let host = Host(vaultID: source, address: "192.0.2.86", label: "here")
        try await add(.host(host)) { if case var .host(there) = $0 { there.label = "there"; $0 = .host(there) } }
        _ = try await move.moveHere()
        journal.update { $0.vaults[source]?.copied = [:] }
        #expect(try await move.advance() == .waiting)
        try await account.sync()
        #expect(try await move.advance() == .finished(items: 1, vaults: 0, copies: 1))
        #expect(try await account.snapshot(of: account.personal.id).hosts.count == 2)
    }
}
