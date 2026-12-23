import Foundation
import Testing
import TermioCore

@Suite struct MigrationJournalTests {
    private func signedIn(_ member: String, _ journal: MigrationJournal = .init()) -> MigrationJournal {
        var journal = journal
        journal.awaitsSignIn = true
        journal.signedIn(as: member)
        return journal
    }

    @Test func progressBelongsToOneAccount() {
        let (local, remote, item) = (VaultID.random(), VaultID.random(), ItemID.random())
        var journal = signedIn("a")
        journal.vaults[local] = .init(remote: remote)
        journal.vaults[local]?.copied[item] = "1"
        #expect(signedIn("a", journal).vaults == journal.vaults)

        // Someone else takes nothing over by signing in, also after "Sign in to sync".
        #expect(signedIn("b", journal) == journal)
        var other = journal
        other.moveHere(to: "b")
        #expect(other.account == "b" && other.vaults.isEmpty)
        var same = journal
        same.moveHere(to: "a")
        #expect(same == journal)
    }

    @Test func aJournalWithoutAnAccountTellsNothingAboutThisOne() throws {
        struct Old: Encodable {
            struct Entry: Encodable {
                var remote: VaultID?
                var knownBeforeCreate: [VaultID]?
                var migrated: Set<ItemID>
            }

            var vaults: [VaultID: Entry]
        }
        let (made, asked, remote) = (VaultID.random(), VaultID.random(), VaultID.random())
        let old = Old(vaults: [
            made: .init(remote: remote, migrated: [.random()]), asked: .init(knownBeforeCreate: [remote], migrated: []),
        ])
        let journal = try JSONDecoder().decode(MigrationJournal.self, from: JSONEncoder().encode(old))
        #expect(journal.account == nil && journal.vaults.count == 2)
        #expect(signedIn("a", journal).vaults.isEmpty)
        var here = journal
        here.moveHere(to: "a")
        #expect(here.account == "a" && here.vaults.isEmpty)
    }

    @Test func aDeletedCacheForgetsWhatHadNotArrived() {
        let (local, first, second) = (VaultID.random(), ItemID.random(), ItemID.random())
        var journal = signedIn("a")
        journal.vaults[local] = .init(remote: .random())
        journal.vaults[local]?.copied = [first: "1", second: "1"]
        journal.vaults[local]?.arrived = [first: "1"]
        journal.cacheDeleted()
        #expect(journal.vaults[local]?.copied == [first: "1"])
    }

    @Test func isStored() {
        let store = DefaultsMigrationJournalStore(key: "test.migration.\(UUID())")
        defer { store.clear() }
        store.update { $0.awaitsSignIn = true }
        #expect(store.load().awaitsSignIn)
        store.clear()
        #expect(store.load() == MigrationJournal())
    }
}
