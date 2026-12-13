import Foundation
import TermioCore

/// Progress of "Sign in to sync", saved as it goes so a retry after a failure (or a quit) neither
/// creates a second shared vault nor depends on luck: local vault → remote vault, and the item
/// ids already written. Re-putting an item is harmless (ids are kept), the journal just avoids
/// the work.
struct MigrationJournal: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        /// The account vault this local vault goes into; nil while its creation is in flight.
        var remote: VaultID?
        /// Remote vaults that existed before the creation started: after a crash between the
        /// create request and recording its id, the one new vault with the same name is ours.
        var knownBeforeCreate: [VaultID]?
        var migrated: Set<ItemID> = []
    }

    /// Local vault id → its progress.
    var vaults: [VaultID: Entry] = [:]
}

/// Where the journal lives (UserDefaults per app profile in the app; memory in tests).
protocol MigrationJournalStore: Sendable {
    func load() -> MigrationJournal
    func save(_ journal: MigrationJournal)
    func clear()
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
