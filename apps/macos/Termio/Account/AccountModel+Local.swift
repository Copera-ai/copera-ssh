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
            migrationJournal.clear()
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

    /// Goes on with a move of an earlier run, or starts the one just chosen ("Sign in to sync").
    func beginLocalMove(into repository: SyncedVaultRepository) async {
        // An unreadable local store is not empty: it stays as it is.
        guard localStoreError == nil, let user else { return }
        localMove = LocalVaultMove(from: local, to: repository, member: user.userId, journal: migrationJournal)
        guard migrateLocalOnReady else { return await moveLocalItems() }
        migrateLocalOnReady = false
        await repository.syncNow()
        await moveLocalItems()
        await refreshVaults()
        if let personal = await repository.vaults().first(where: { $0.kind == .personal }) { await store?.start(selecting: personal.id) }
    }

    /// Copies every local vault into the account (personal → personal, the others → new shared vaults
    /// of the same name), and deletes the local store once the server has everything. Asked again after
    /// every sync and at every launch until then.
    func moveLocalItems(isRetry: Bool = false, isThere: Bool = false) async {
        guard let localMove else { return }
        guard !isMoving else {
            movesAgain = true
            return
        }
        isMoving = true
        defer { isMoving = false }
        var isRetry = isRetry
        repeat {
            movesAgain = false
            do {
                let outcome = if !isRetry {
                    try await localMove.advance()
                } else {
                    switch moveProblem?.question {
                    case .ofAnotherAccount, .ofUnknownAccount: try await localMove.moveHere()
                    case .vaultChanged where isThere: try await localMove.continueThere()
                    case .vaultChanged: try await localMove.useNewVaults()
                    case nil: try await localMove.retry()
                    }
                }
                await show(outcome, of: localMove)
            } catch {
                Logger(subsystem: Bundle.main.bundleIdentifier ?? "app", category: "account")
                    .error("moving the local vaults failed: \(String(describing: error), privacy: .public)")
                if self.localMove === localMove { moveProblem = MoveProblem(reason: AccountCopy.describe(error)) }
            }
            isRetry = false
        } while movesAgain && self.localMove === localMove
    }

    /// The button of the banner (`HeldCopy.moveButton`), or its alternative: "Continue there".
    func retryLocalMove(isThere: Bool = false) async {
        busy = true
        defer { busy = false }
        await repository?.syncNow() // What the account has by now decides where the items go.
        await moveLocalItems(isRetry: true, isThere: isThere)
        await repository?.syncNow()
        await refreshHeld()
    }

    private func show(_ outcome: LocalVaultMove.Outcome, of move: LocalVaultMove) async {
        if case let .finished(items, vaults, copies) = outcome {
            reopenEmptyLocalStore()
            if repository == nil { // Signed out meanwhile.
                await router.use(local)
                await store?.start()
            }
            if localMove === move {
                localMove = nil
                moveProblem = nil
                notice = HeldCopy.moved(items: items, vaults: vaults, copies: copies).map { AccountNotice($0) }
                await refreshVaults()
            }
        } else if localMove === move {
            if case let .stopped(problem) = outcome { moveProblem = problem } else { moveProblem = nil }
            if outcome == .nothing { localMove = nil }
        }
    }

    /// Per profile, so two DEBUG instances never share progress.
    var migrationJournal: DefaultsMigrationJournalStore {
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
}
