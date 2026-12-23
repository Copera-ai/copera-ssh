import APIKit
import Foundation
import GRDB
import TermioCore
import VaultCrypto

/// `VaultRepository` over the encrypted cache and the sync engine (`docs/E2E.md` §6–§10):
/// decrypts on load into in-memory models, seals every write into the outbox and pushes it
/// with `baseRev`, pulls `changes` per vault (also when SSE says so), merges conflicts per
/// top-level field, follows key rotations and exposes a sync status per vault.
public actor SyncedVaultRepository: VaultRepository {
    let context: AccountContext
    let api: any TermioAPI
    let cache: SyncCache
    var runtimes: [VaultID: VaultRuntime] = [:]
    private var changeSubscribers: [UUID: AsyncStream<VaultChange>.Continuation] = [:]
    private var notificationSubscribers: [UUID: AsyncStream<SyncNotification>.Continuation] = [:]
    /// Engine bookkeeping (see `SyncedVaultRepository+Engine.swift`).
    var engine = EngineState()
    /// One round or sharing operation at a time, across its awaits. Edits do not wait for it.
    private var networkIsBusy = false
    private var networkQueue: [CheckedContinuation<Void, Never>] = []

    init(context: AccountContext, api: any TermioAPI, cache: SyncCache) {
        self.context = context
        self.api = api
        self.cache = cache
    }

    // MARK: Loading

    /// Rebuilds every vault from the cache (works offline): opens the cached grants, decrypts
    /// items and replays the outbox on top.
    func loadFromCache() {
        guard let records = try? cache.vaultRecords() else { return }
        for record in records {
            guard let info = try? record.decodedInfo(), let vault = Codec.vault(info) else { continue }
            let highest = (try? cache.read { try $0.highestKeyVersion(vaultId: record.id) }) ?? 0
            var runtime = VaultRuntime(
                info: info, cursor: record.cursor, localMaxKeyVersion: max(highest, record.localMaxKeyVersion),
                snapshot: .empty(vault), removed: record.removed, position: record.position
            )
            openCachedGrants(&runtime)
            runtimes[vault.id] = runtime
            rebuildSnapshot(vault.id)
        }
        linkQueuedMoves()
    }

    // MARK: Network turns

    /// Waits for its turn; every call needs its ``releaseNetwork()``. Never call ``syncNow()`` in between.
    func acquireNetwork() async {
        guard networkIsBusy else {
            networkIsBusy = true
            return
        }
        await withCheckedContinuation { networkQueue.append($0) }
    }

    func releaseNetwork() {
        if networkQueue.isEmpty { networkIsBusy = false } else { networkQueue.removeFirst().resume() }
    }

    // MARK: VaultRepository

    public func vaults() -> [Vault] {
        runtimes.values.filter { !$0.removed }.sorted { ($0.position, $0.id.rawValue) < ($1.position, $1.id.rawValue) }
            .map(\.snapshot.vault)
    }

    public func snapshot(of vault: VaultID) throws -> VaultSnapshot {
        guard let runtime = runtimes[vault], !runtime.removed else { throw VaultRepositoryError.vaultNotFound(vault) }
        return runtime.snapshot
    }

    public func save(_ item: VaultItem) throws {
        try commit(VaultEdits.saving(item, in: snapshot(of: item.vaultID)))
    }

    public func remove(_ ids: [ItemID], in vault: VaultID) throws {
        try commit(VaultEdits.removing(ids, from: snapshot(of: vault)))
    }

    public func addTag(_ tag: String, in vault: VaultID) throws {
        try commit(VaultEdits.addingTag(tag, to: snapshot(of: vault)))
    }

    public func renameTag(_ tag: String, to newName: String, in vault: VaultID) throws {
        guard let renamed = try VaultEdits.renamingTag(tag, to: newName, in: snapshot(of: vault)) else { return }
        try commit(renamed)
    }

    public func deleteTag(_ tag: String, in vault: VaultID) throws {
        try commit(VaultEdits.deletingTag(tag, in: snapshot(of: vault)))
    }

    public func changes() -> AsyncStream<VaultChange> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: VaultChange.self, bufferingPolicy: .bufferingNewest(32))
        changeSubscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.dropChangeSubscriber(id) } }
        return stream
    }

    private func dropChangeSubscriber(_ id: UUID) { changeSubscribers[id] = nil }

    /// Verification, pairing and membership events for the UI flows.
    public func notifications() -> AsyncStream<SyncNotification> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: SyncNotification.self, bufferingPolicy: .bufferingNewest(64))
        notificationSubscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.dropNotificationSubscriber(id) } }
        return stream
    }

    private func dropNotificationSubscriber(_ id: UUID) { notificationSubscribers[id] = nil }

    func notifyChange(_ vault: VaultID?) {
        for continuation in changeSubscribers.values { continuation.yield(VaultChange(vaultID: vault)) }
    }

    func post(_ notification: SyncNotification) {
        for continuation in notificationSubscribers.values { continuation.yield(notification) }
    }

    func finishSubscribers() {
        for continuation in changeSubscribers.values { continuation.finish() }
        for continuation in notificationSubscribers.values { continuation.finish() }
        changeSubscribers = [:]
        notificationSubscribers = [:]
    }

    // MARK: Status

    public func status(of vault: VaultID) -> VaultSyncStatus? {
        guard let runtime = runtimes[vault] else { return nil }
        let id = vault.rawValue
        let counts = try? cache.read { db in
            let unsent = try db.unsentCount(vaultId: id)
            return (
                unsent: unsent,
                // Without access nothing goes out by itself.
                refused: runtime.info.me.state == .pending ? unsent : try db.refusedCount(vaultId: id),
                unreadable: runtime.oldestVisibleKeyVersion == nil ? 0 : try db.unreadableItems(vaultId: id).count
            )
        }
        return VaultSyncStatus(
            phase: runtime.phase, pendingChanges: counts?.unsent ?? 0, readOnly: runtime.isReadOnly,
            lastSyncedAt: runtime.lastSyncedAt, showsStaleItems: runtime.phase == .waitingForKey,
            refusedChanges: counts?.refused ?? 0, unreadableItems: counts?.unreadable ?? 0
        )
    }

    public func statuses() -> [VaultID: VaultSyncStatus] {
        var result: [VaultID: VaultSyncStatus] = [:]
        for id in runtimes.keys where runtimes[id]?.removed == false { result[id] = status(of: id) }
        return result
    }

    /// The server's view of a vault (role, owner, member count, `keyVersion`).
    public func info(of vault: VaultID) -> APIVault? { runtimes[vault]?.info }

    func setPhase(_ vault: VaultID, _ phase: VaultSyncStatus.Phase) {
        guard runtimes[vault] != nil, runtimes[vault]?.phase != phase else { return }
        runtimes[vault]?.phase = phase
        if phase == .synced { runtimes[vault]?.lastSyncedAt = Date() }
        rebuildIfNeeded(vault)
        post(.statusChanged(vault))
    }

    // MARK: Writes

    func requireWritable(_ vault: VaultID) throws {
        guard let runtime = runtimes[vault], !runtime.removed else { throw VaultRepositoryError.vaultNotFound(vault) }
        if runtime.info.me.role == .viewer { throw VaultRepositoryError.readOnly(vault) }
        if case .waitingForKey = runtime.phase { throw SyncError.waitingForKey(vault) }
        if runtime.isReadOnly { throw SyncError.readOnly(vault) }
    }

    func commit(_ newSnapshot: VaultSnapshot) throws { try commit([newSnapshot]) }

    /// Seals every changed item into the outbox (deletes as tombstones, then the tag list item that
    /// follows `snapshot.tags`), all or nothing, and only then shows the edit.
    /// - Parameters:
    ///   - edited: the edited vaults, in the order to push them.
    ///   - guest: this item comes from outside the account and gives way to what others write.
    ///   - before: stored with them, or not at all, and before them.
    ///   - also: the same, after them. It returns the moves it ended.
    func commit(
        _ edited: [VaultSnapshot], guest: ItemID? = nil, before: ((Database) throws -> Void)? = nil, also: ((Database) throws -> Set<StoppedMove>)? = nil
    ) throws {
        for snapshot in edited { try requireWritable(snapshot.vault.id) }
        var stored = edited
        var merged: Set<VaultID> = []
        var stopped: Set<StoppedMove> = []
        try cache.write { db in
            try before?(db)
            for index in stored.indices {
                guard let runtime = runtimes[stored[index].vault.id] else { continue }
                let old = runtime.snapshot
                let writes = VaultEdits.diff(old, stored[index]) + VaultEdits.reconcileTagList(&stored[index], previous: old)
                for write in writes where try enqueue(write, in: runtime, yields: write.id == guest, db: db) { merged.insert(runtime.id) }
            }
            stopped = try also?(db) ?? []
        }
        for snapshot in stored {
            runtimes[snapshot.vault.id]?.snapshot = snapshot
            if merged.contains(snapshot.vault.id) { rebuildSnapshot(snapshot.vault.id) }
            notifyChange(snapshot.vault.id)
            post(.statusChanged(snapshot.vault.id))
        }
        show(stopped)
        schedulePush()
    }

    /// Seals and queues one write. A delete of an item the server never saw just drops it.
    /// - Parameter replacesUnreadable: a person chose to replace a version this app cannot read.
    ///   Without that choice the change is kept and shown (§8.4).
    /// - Returns: true when what is stored may differ from what was written: the edit was merged with
    ///   a newer version.
    @discardableResult
    func enqueue(
        _ write: VaultEdits.Write, in runtime: VaultRuntime, replacesUnreadable: Bool = false, yields: Bool = false, db: Database
    ) throws -> Bool {
        let (vault, item) = (runtime.id.rawValue, write.id.string)
        let server = try db.item(vaultId: vault, itemId: item)
        let waiting = try db.outboxEntry(vaultId: vault, itemId: item)
        if write.document == nil, server?.deleted ?? true, try db.sent(vaultId: vault, itemId: item).isEmpty {
            if let waiting { try db.deleteOutbox(id: waiting.id) }
            if try !db.isMovedAway(vaultId: vault, itemId: item) { try db.forgetMoved(to: vault, itemId: item) }
            return false
        }
        if write.document != nil { try db.keepMoved(vaultId: vault, itemId: item) }
        guard let key = runtime.currentKey else { throw SyncError.vaultKeyUnavailable(runtime.id) }
        let isHeld = write.document != nil && server?.unreadable == true && !replacesUnreadable && waiting?.state != .pending
        let cipher = try ItemCipher(vaultId: Codec.vaultObjectId(runtime.id), vaultKey: key)
        let blob = try write.document.map { try ItemCodec.seal($0, itemId: write.id, cipher: cipher) }
        let state: OutboxState = isHeld ? .unreadable : .pending
        if let blob, var edited = waiting, edited.isBehind, server?.unreadable != true || isHeld {
            // The edit is on content that lacks what others wrote since.
            (edited.keyVersion, edited.blob, edited.deleted, edited.state) = (key.keyVersion, blob, false, state)
            edited.edits += 1
            try mergeAgain(edited, itemId: write.id, runtime: runtime, db: db)
            return true
        }
        try db.enqueue(
            vaultId: vault, itemId: item, baseRev: server?.rev ?? 0, keyVersion: key.keyVersion, blob: blob, state: state, yields: yields
        )
        return false
    }

    // MARK: Snapshot building

    /// Only when a change of phase, key or access shows or hides items.
    func rebuildIfNeeded(_ vault: VaultID) {
        guard let runtime = runtimes[vault], runtime.builtFor != runtime.oldestVisibleKeyVersion else { return }
        rebuildSnapshot(vault)
        notifyChange(vault)
    }

    /// Recomputes a vault's snapshot from the sealed cache: what the server has, then the outbox.
    /// Every item was checked when it was received (§8.4).
    func rebuildSnapshot(_ vault: VaultID) {
        guard let runtime = runtimes[vault] else { return }
        let oldest = runtime.oldestVisibleKeyVersion
        var documents: [ItemID: ItemCodec.Document] = [:]
        if let oldest {
            for record in (try? cache.items(vaultId: vault.rawValue)) ?? []
                where record.keyVersion >= oldest && record.keyVersion <= runtime.localMaxKeyVersion {
                guard let itemId = ItemID(string: record.itemId) else { continue }
                documents[itemId] = ItemCodec.open(record.readable, itemId: itemId, vaultId: vault, keys: runtime.keys)
            }
            for entry in (try? cache.outbox(vaultId: vault.rawValue)) ?? [] {
                guard let itemId = ItemID(string: entry.itemId) else { continue }
                if entry.blob == nil {
                    documents[itemId] = nil
                } else if let document = ItemCodec.open(entry.version, itemId: itemId, vaultId: vault, keys: runtime.keys) {
                    documents[itemId] = document
                }
            }
        }
        runtimes[vault]?.builtFor = oldest
        runtimes[vault]?.snapshot = VaultEdits.makeSnapshot(vault: runtime.snapshot.vault, documents: documents)
    }
}
