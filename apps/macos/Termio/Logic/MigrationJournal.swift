import Foundation
import TermioCore

/// How far moving the vaults on this Mac into an account got ("Sign in to sync"), saved after every
/// step, so a later try, also after a quit, neither makes a second shared vault nor copies everything
/// again. Ids and versions only.
struct MigrationJournal: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        /// The account vault this local vault goes into; nil while its creation is in flight.
        var remote: VaultID?
        /// Remote vaults that existed before the creation started: after a crash between the
        /// create request and recording its id, only a new vault can be the one that was made.
        var knownBeforeCreate: [VaultID]?
        /// The version of every item saved to `remote`, which may not have reached the server.
        var copied: [ItemID: String] = [:]
        /// The version of every item the server accepted. What happens to it in the account after
        /// that is not undone.
        var arrived: [ItemID: String] = [:]
        /// Items the server refused in the copied version.
        var refused: Set<ItemID> = []
        /// Items that have another id in the account, where theirs is taken by another version.
        var copies: [ItemID: ItemID] = [:]
        /// What the account showed of an item after each save (`ArrivalReport.versions`): while it still
        /// does, nobody else changed it.
        var written: [ItemID: Set<String>] = [:]
        /// The last of them: any other means that the server does not have the copied version.
        var lastWritten: [ItemID: String] = [:]
        var tags: Set<String> = []
        /// Every item and tag reached the server.
        var isComplete = false

        init(remote: VaultID? = nil, knownBeforeCreate: [VaultID]? = nil) {
            self.remote = remote
            self.knownBeforeCreate = knownBeforeCreate
        }

        /// Its id in the account.
        func id(of item: VaultItem) -> ItemID { copies[item.id] ?? item.id }

        mutating func wrote(_ item: ItemID, _ version: String, as shown: String?) {
            copied[item] = version
            refused.remove(item)
            lastWritten[item] = shown
            if let shown { written[item, default: []].insert(shown) }
        }

        /// What an earlier version did not record starts empty.
        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            remote = try values.decodeIfPresent(VaultID.self, forKey: .remote)
            knownBeforeCreate = try values.decodeIfPresent([VaultID].self, forKey: .knownBeforeCreate)
            copied = try values.decodeIfPresent([ItemID: String].self, forKey: .copied) ?? [:]
            arrived = try values.decodeIfPresent([ItemID: String].self, forKey: .arrived) ?? [:]
            refused = try values.decodeIfPresent(Set<ItemID>.self, forKey: .refused) ?? []
            copies = try values.decodeIfPresent([ItemID: ItemID].self, forKey: .copies) ?? [:]
            written = try values.decodeIfPresent([ItemID: Set<String>].self, forKey: .written) ?? [:]
            lastWritten = try values.decodeIfPresent([ItemID: String].self, forKey: .lastWritten) ?? [:]
            tags = try values.decodeIfPresent(Set<String>.self, forKey: .tags) ?? []
            isComplete = try values.decodeIfPresent(Bool.self, forKey: .isComplete) ?? false
        }
    }

    /// The member whose account the vaults go into; nil until someone signed in.
    var account: String?
    /// "Sign in to sync" was chosen: the vaults go to whoever signs in next.
    var awaitsSignIn = false
    /// Local vault id → its progress.
    var vaults: [VaultID: Entry] = [:]

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        account = try values.decodeIfPresent(String.self, forKey: .account)
        awaitsSignIn = try values.decodeIfPresent(Bool.self, forKey: .awaitsSignIn) ?? false
        vaults = try values.decodeIfPresent([VaultID: Entry].self, forKey: .vaults) ?? [:]
    }

    /// Someone signed in. A move into another account goes on being that one's until ``moveHere(to:)``.
    /// Progress without a recorded account does not tell whose vaults it names: it does not count.
    mutating func signedIn(as member: String) {
        guard awaitsSignIn else { return }
        awaitsSignIn = false
        guard account == nil else { return }
        vaults = [:]
        account = member
    }

    /// "Move them here": what was moved into another account does not count for this one.
    mutating func moveHere(to member: String) {
        guard account != member else { return }
        vaults = [:]
        account = member
    }

    /// "Back" on the sign-in screen, or a sign-out before anyone was signed in.
    mutating func signInCancelled() { awaitsSignIn = false }

    /// The account's data left this Mac: what had not reached the server is copied again.
    mutating func cacheDeleted() {
        vaults = vaults.mapValues { entry in
            guard !entry.isComplete else { return entry }
            var known = MigrationJournal.Entry(remote: entry.remote, knownBeforeCreate: entry.knownBeforeCreate)
            (known.copied, known.arrived) = (entry.arrived, entry.arrived)
            (known.copies, known.written) = (entry.copies, entry.written)
            return known
        }
    }
}

/// Where the journal lives (UserDefaults per app profile in the app; memory in tests).
protocol MigrationJournalStore: Sendable {
    func load() -> MigrationJournal
    func save(_ journal: MigrationJournal)
    func clear()
}

extension MigrationJournalStore {
    func update(_ change: (inout MigrationJournal) -> Void) {
        var journal = load()
        let before = journal
        change(&journal)
        if journal != before { save(journal) }
    }
}

struct DefaultsMigrationJournalStore: MigrationJournalStore {
    let key: String

    func load() -> MigrationJournal {
        guard let data = UserDefaults.standard.data(forKey: key),
              let journal = try? JSONDecoder().decode(MigrationJournal.self, from: data) else { return MigrationJournal() }
        return journal
    }

    func save(_ journal: MigrationJournal) {
        if let data = try? JSONEncoder().encode(journal) { UserDefaults.standard.set(data, forKey: key) }
    }

    func clear() { UserDefaults.standard.removeObject(forKey: key) }
}
