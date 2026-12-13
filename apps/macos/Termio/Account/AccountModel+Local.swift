import Foundation
import OSLog
import SyncKit
import TermioCore

// MARK: Local only vaults

extension AccountModel {
    /// Vaults are managed on this Mac (not signed in).
    var managesLocalVaults: Bool { mode != .account }

    /// "New vault…" while signed out: a non-personal vault on this Mac.
    func addLocalVault(name: String) async -> Vault? {
        let vault = Vault(id: .random(), name: name.trimmingCharacters(in: .whitespaces), kind: .shared)
        var added: Vault?
        await perform {
            try await local.addVault(vault)
            added = vault
        }
        await store?.reload()
        return added
    }

    func renameLocalVault(_ vault: VaultID, to name: String) async {
        await perform { try await local.renameVault(vault, to: name.trimmingCharacters(in: .whitespaces)) }
        await store?.reload()
    }

    /// Deletes a non-personal local vault and its items; shows the personal vault if it was open.
    func deleteLocalVault(_ vault: VaultID) async {
        guard await local.vaults().first(where: { $0.id == vault })?.kind != .personal else { return }
        await perform { try await local.deleteVault(vault) }
        if store?.currentVaultID == vault { await store?.start() } else { await store?.reload() }
    }

    // MARK: Store unavailable

    /// "Start over" on the `.localStoreUnavailable` gate (after the user confirmed): deletes the
    /// unreadable store and its key, then opens a fresh one.
    func startOverLocalStore() async {
        #if DEBUG
        if fakesLocalStoreError {
            fakesLocalStoreError = false
            localStoreError = nil
            return
        }
        #endif
        await perform {
            try localStore.deleteStore()
            let fresh = try localStore.open()
            local = fresh
            localStoreError = nil
            if repository == nil {
                await router.use(fresh)
                await store?.start()
            }
        }
    }

    // MARK: Local only → account

    /// "Sign in to sync": copies every local vault into the account (personal → personal, the
    /// others → new shared vaults of the same name), then wipes the local store and opens an
    /// empty one for a later sign-out. On failure the local data stays and the error is shown.
    func migrateLocalItems() async {
        migrateLocalOnReady = false
        guard let repository else { return }
        await repository.syncNow()
        guard let personal = await repository.vaults().first(where: { $0.kind == .personal }) else {
            error = "The personal vault is not ready yet; your local items were kept."
            return
        }
        var migrated = false
        await perform {
            let journal = migrationJournal
            let result = try await LocalVaultMigration.migrateAll(
                from: local, to: repository, personal: personal.id, journal: journal
            ) { name in
                try await repository.createSharedVault(name: name).id
            }
            try await local.wipe()
            journal.clear()
            migrated = true
            notice = Self.migrationNotice(result, personal: personal.name)
        }
        if migrated { reopenEmptyLocalStore() }
        await refreshVaults()
        await store?.start(selecting: personal.id)
    }

    /// Per profile, so two DEBUG instances never share progress.
    private var migrationJournal: DefaultsMigrationJournalStore {
        DefaultsMigrationJournalStore(key: "account.migration" + (profile.name.map { ".\($0)" } ?? ""))
    }

    private func reopenEmptyLocalStore() {
        let opened = localStore.openOrFallback()
        local = opened.store
        if let error = opened.error {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "app", category: "account")
                .error("local vaults reopen failed: \(String(describing: error), privacy: .public)")
        }
    }

    private static func migrationNotice(_ result: LocalVaultMigration.Result, personal: String) -> String? {
        guard result.items > 0 || result.vaults > 0 else { return nil }
        let items = "\(result.items) local item\(result.items == 1 ? "" : "s")"
        guard result.vaults > 0 else { return "\(items) moved into \(personal)." }
        return "\(items) and \(result.vaults) vault\(result.vaults == 1 ? "" : "s") moved into your account."
    }
}
