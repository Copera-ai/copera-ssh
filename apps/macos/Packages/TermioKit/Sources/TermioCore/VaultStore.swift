import Foundation
import Observation

/// Save indicator of a details panel: spinner while saving, check once saved.
public enum SaveStatus: Hashable, Sendable {
    case idle
    case saving
    case saved
}

/// Main-actor façade over a `VaultRepository` for the UI: the vault list, the current vault's
/// snapshot, and debounced auto-save with optimistic updates (the card subtitle changes while
/// typing). Repository changes from elsewhere (Phase 7 sync) reload the snapshot; pending local
/// edits are re-applied on top so typing is never undone.
@MainActor
@Observable
public final class VaultStore {
    public let repository: any VaultRepository
    public private(set) var vaults: [Vault] = []
    public private(set) var snapshot: VaultSnapshot
    public private(set) var saveStatus: [ItemID: SaveStatus] = [:]
    public var lastError: String?
    public var currentVaultID: VaultID { snapshot.vault.id }

    /// Debounce for auto-save, in seconds.
    public var saveDelay: Duration = .milliseconds(450)

    private var pending: [ItemID: VaultItem] = [:]
    private var saveTasks: [ItemID: Task<Void, Never>] = [:]
    private var listener: Task<Void, Never>?

    public init(repository: any VaultRepository, placeholder: Vault) {
        self.repository = repository
        snapshot = .empty(placeholder)
    }

    /// Loads the vault list, selects `vault` (or the personal vault) and starts listening.
    public func start(selecting vault: VaultID? = nil) async {
        vaults = await repository.vaults()
        let initial = vault ?? vaults.first { $0.kind == .personal }?.id ?? vaults.first?.id
        if let initial { await switchVault(to: initial) }
        guard listener == nil else { return }
        let stream = await repository.changes()
        listener = Task { [weak self] in
            for await change in stream {
                guard let self else { return }
                await self.handle(change)
            }
        }
    }

    public func switchVault(to vault: VaultID) async {
        await flushPendingSaves()
        do {
            snapshot = try await repository.snapshot(of: vault)
        } catch {
            lastError = "\(error)"
        }
    }

    public func reload() async {
        vaults = await repository.vaults()
        let vault = currentVaultID
        // The user may switch vaults meanwhile: what comes back is then of no use.
        guard let fresh = try? await repository.snapshot(of: vault), vault == currentVaultID else { return }
        var merged = fresh
        for item in pending.values where item.vaultID == merged.vault.id {
            InMemoryVaultRepository.put(item, into: &merged)
        }
        snapshot = merged
    }

    private func handle(_ change: VaultChange) async {
        if change.vaultID == nil || change.vaultID == currentVaultID { await reload() }
    }

    // MARK: Writes

    /// Applies an edit now and saves it after the debounce (auto-save while typing).
    public func update(_ item: VaultItem) {
        guard item.vaultID == currentVaultID else { return }
        if case let .group(group) = item, snapshot.wouldCreateCycle(group: group.id, newParent: group.parentID) {
            lastError = "A group cannot be inside itself."
            return
        }
        pending[item.id] = item
        InMemoryVaultRepository.put(item, into: &snapshot)
        saveStatus[item.id] = .saving
        saveTasks[item.id]?.cancel()
        let delay = saveDelay
        saveTasks[item.id] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.commit(item.id)
        }
    }

    /// Saves immediately (create, picker choices).
    public func save(_ item: VaultItem) async {
        pending[item.id] = item
        if item.vaultID == currentVaultID { InMemoryVaultRepository.put(item, into: &snapshot) }
        await commit(item.id)
    }

    public func flushPendingSaves() async {
        for id in Array(pending.keys) {
            saveTasks[id]?.cancel()
            await commit(id)
        }
    }

    private func commit(_ id: ItemID) async {
        guard let item = pending[id] else { return }
        saveTasks[id] = nil
        var failure: (any Error)?
        do {
            try await repository.save(item)
        } catch {
            failure = error
            lastError = Self.describe(error)
        }
        // A newer edit made during the save has its own timer and stays pending.
        if pending[id] == item {
            pending[id] = nil
            saveStatus[id] = failure == nil ? .saved : .idle
        }
        if failure != nil { await reload() }
    }

    public func remove(_ ids: [ItemID]) async {
        for id in ids {
            pending[id] = nil
            saveTasks[id]?.cancel()
        }
        await perform { try await $0.remove(ids, in: self.currentVaultID) }
    }

    @discardableResult
    public func duplicate(_ id: ItemID) async -> ItemID? {
        await flushPendingSaves()
        guard let item = snapshot.item(id) else { return nil }
        do {
            let copy = try await repository.duplicate(item)
            await reload()
            return copy.id
        } catch {
            lastError = Self.describe(error)
            return nil
        }
    }

    public func transfer(_ ids: [ItemID], to vault: VaultID, mode: TransferMode, keys: KeyReferencePolicy) async {
        await flushPendingSaves()
        let source = currentVaultID
        await perform {
            _ = try await $0.transfer(TransferRequest(ids: ids, from: source, to: vault, mode: mode, keys: keys))
        }
    }

    public func addTag(_ tag: String) async { await perform { try await $0.addTag(tag, in: self.currentVaultID) } }

    public func renameTag(_ tag: String, to name: String) async {
        await flushPendingSaves()
        await perform { try await $0.renameTag(tag, to: name, in: self.currentVaultID) }
    }

    public func deleteTag(_ tag: String) async {
        await flushPendingSaves()
        await perform { try await $0.deleteTag(tag, in: self.currentVaultID) }
    }

    private func perform(_ work: (any VaultRepository) async throws -> Void) async {
        do {
            try await work(repository)
        } catch {
            lastError = Self.describe(error)
        }
        await reload()
    }

    // MARK: Reads

    /// True when any referenced key of these items lives in the current vault (move/copy asks
    /// whether to copy keys along).
    public func referencesKeys(_ ids: [ItemID]) -> Bool {
        let snapshot = snapshot
        let vault = currentVaultID
        return ids.contains { id in
            if let host = snapshot.hosts[id] { return snapshot.effectiveConfig(for: host).keyID != nil }
            if let group = snapshot.groups[id] {
                // Mirrors what a transfer with `.copyKeys` would copy: valid keys set in the
                // subtree, plus a key inherited from a group left behind.
                let tree = snapshot.subtree(of: id)
                let validKey: (ItemID?) -> Bool = { $0.map { snapshot.keys[$0] != nil } ?? false }
                let inherited = ConfigResolver.ancestors(of: group.parentID, vault: vault, groups: snapshot.groups)
                    .contains { validKey($0.keyID) }
                return inherited || tree.contains { validKey(snapshot.groups[$0]?.keyID) }
                    || snapshot.hosts.values.contains { ($0.parentID.map(tree.contains) ?? false) && validKey($0.keyID) }
            }
            return false
        }
    }

    static func describe(_ error: any Error) -> String {
        switch error as? VaultRepositoryError {
        case .vaultNotFound: "That vault is not available."
        case .itemNotFound: "That item no longer exists."
        case .invalidReference: "A referenced group or key is not in this vault."
        case .cycle: "A group cannot be inside itself."
        case .readOnly: "You can only view this vault."
        case nil: error.localizedDescription
        }
    }
}
