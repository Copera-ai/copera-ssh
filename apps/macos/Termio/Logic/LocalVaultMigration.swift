import Foundation
import TermioCore

/// "Sign in to sync": moves what was created in "Local only" mode into the account. The personal
/// vault goes into the account's personal vault, every other local vault into a new shared vault
/// of the same name. Item ids are random and stay valid in a fresh vault, so references
/// (`parentID`, `keyID`) survive unchanged; only `vaultID` is rewritten. Writes keys first, then
/// groups parents-first, then hosts and known hosts, so every reference exists when it is saved.
enum LocalVaultMigration {
    struct Result: Equatable {
        /// Items written, over every vault.
        var items = 0
        /// Shared vaults created for the non-personal local vaults.
        var vaults = 0
    }

    static func items(from snapshot: VaultSnapshot, into vault: VaultID) -> [VaultItem] {
        var result: [VaultItem] = []
        for var key in snapshot.keys.values.sorted(by: { $0.metadata.createdAt < $1.metadata.createdAt }) {
            key.vaultID = vault
            result.append(.key(key))
        }
        func depth(_ group: HostGroup) -> Int {
            ConfigResolver.ancestors(of: group.parentID, vault: group.vaultID, groups: snapshot.groups).count
        }
        for var group in snapshot.groups.values.sorted(by: { (depth($0), $0.name) < (depth($1), $1.name) }) {
            // A parent outside the snapshot would dangle: the group lands at the root.
            if let parent = group.parentID, snapshot.groups[parent] == nil { group.parentID = nil }
            group.vaultID = vault
            result.append(.group(group))
        }
        for var host in snapshot.hosts.values.sorted(by: { $0.metadata.createdAt < $1.metadata.createdAt }) {
            if let parent = host.parentID, snapshot.groups[parent] == nil { host.parentID = nil }
            if let key = host.keyID, snapshot.keys[key] == nil { host.keyID = nil }
            host.vaultID = vault
            result.append(.host(host))
        }
        for var known in snapshot.knownHosts.values.sorted(by: { $0.addedAt < $1.addedAt }) {
            known.vaultID = vault
            result.append(.knownHost(known))
        }
        return result
    }

    /// Copies one vault's items, then its tags, skipping items the journal already records and
    /// recording each one written. Returns the number of items written now.
    @discardableResult
    static func copy(
        _ source: VaultID, from local: any VaultRepository, to destination: any VaultRepository, vault: VaultID,
        journal: JournalCursor? = nil
    ) async throws -> Int {
        let snapshot = try await local.snapshot(of: source)
        var written = 0
        for item in items(from: snapshot, into: vault) where !(journal?.isMigrated(item.id, in: source) ?? false) {
            try await destination.save(item)
            journal?.markMigrated(item.id, in: source)
            written += 1
        }
        for tag in snapshot.tags { try await destination.addTag(tag, in: vault) }
        return written
    }

    /// Copies every local vault: the personal one into `personal`, every other one into the
    /// vault `createVault(name)` returns. Stops at the first error (the local data is untouched).
    /// With a journal, a retry reuses the vaults already created and skips the items already
    /// written; the caller clears the journal once the local store is wiped.
    static func migrateAll(
        from local: any VaultRepository, to destination: any VaultRepository, personal: VaultID,
        journal store: (any MigrationJournalStore)? = nil,
        createVault: @Sendable (String) async throws -> VaultID
    ) async throws -> Result {
        let journal = store.map(JournalCursor.init)
        var result = Result()
        for source in await local.vaults() {
            let target: VaultID
            if source.kind == .personal {
                target = personal
            } else if let recorded = try await recordedVault(for: source, in: destination, journal: journal) {
                target = recorded
            } else {
                journal?.beginCreate(source.id, known: await destination.vaults().map(\.id))
                target = try await createVault(source.name)
                journal?.finishCreate(source.id, remote: target)
                result.vaults += 1
            }
            result.items += try await copy(source.id, from: local, to: destination, vault: target, journal: journal)
        }
        return result
    }

    /// The remote vault a previous attempt created for `source`: the recorded one if it still
    /// exists, or, when the attempt stopped before recording it, the single new vault of that name.
    private static func recordedVault(
        for source: Vault, in destination: any VaultRepository, journal: JournalCursor?
    ) async throws -> VaultID? {
        guard let entry = journal?.entry(source.id) else { return nil }
        let remote = await destination.vaults()
        if let id = entry.remote { return remote.contains { $0.id == id } ? id : nil }
        guard let known = entry.knownBeforeCreate else { return nil }
        let fresh = remote.filter { !known.contains($0.id) && $0.name == source.name && $0.kind != .personal }
        guard fresh.count == 1, let found = fresh.first else { return nil }
        journal?.finishCreate(source.id, remote: found.id)
        return found.id
    }

    /// True when "Local only" holds anything worth migrating: an item in any vault, or a vault
    /// the user created.
    static func hasContent(_ local: any VaultRepository) async -> Bool {
        for vault in await local.vaults() {
            if vault.kind != .personal { return true }
            if let snapshot = try? await local.snapshot(of: vault.id), hasContent(snapshot) { return true }
        }
        return false
    }

    static func hasContent(_ snapshot: VaultSnapshot) -> Bool {
        !(snapshot.hosts.isEmpty && snapshot.groups.isEmpty && snapshot.keys.isEmpty && snapshot.knownHosts.isEmpty)
    }
}

/// Reads and writes the journal through its store after every step.
final class JournalCursor: @unchecked Sendable {
    private let store: any MigrationJournalStore
    private var journal: MigrationJournal

    init(_ store: any MigrationJournalStore) {
        self.store = store
        journal = store.load()
    }

    func entry(_ vault: VaultID) -> MigrationJournal.Entry? { journal.vaults[vault] }

    func isMigrated(_ item: ItemID, in vault: VaultID) -> Bool { journal.vaults[vault]?.migrated.contains(item) ?? false }

    func markMigrated(_ item: ItemID, in vault: VaultID) {
        journal.vaults[vault, default: .init()].migrated.insert(item)
        store.save(journal)
    }

    func beginCreate(_ vault: VaultID, known: [VaultID]) {
        journal.vaults[vault, default: .init()].knownBeforeCreate = known
        store.save(journal)
    }

    func finishCreate(_ vault: VaultID, remote: VaultID) {
        journal.vaults[vault, default: .init()].remote = remote
        journal.vaults[vault]?.knownBeforeCreate = nil
        store.save(journal)
    }
}
