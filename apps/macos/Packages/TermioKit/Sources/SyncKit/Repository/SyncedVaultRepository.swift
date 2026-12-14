import APIKit
import Foundation
import TermioCore
import VaultCrypto

/// Per-vault runtime state. Plaintext (the snapshot) and vault keys live only here, in memory.
struct VaultRuntime {
    var info: APIVault
    var cursor: Int
    var localMaxKeyVersion: Int
    var keys: [Int: VaultKey] = [:]
    var snapshot: VaultSnapshot
    var phase: VaultSyncStatus.Phase = .syncing
    var lastSyncedAt: Date?
    var removed: Bool
    var position: Int

    var id: VaultID { snapshot.vault.id }
    var currentKey: VaultKey? { keys[localMaxKeyVersion] }
    var isOwner: Bool { info.me.role == .owner }
    /// An active owner or manager: may grant, rotate and change access.
    var isActiveGranter: Bool { info.me.state == .active && info.me.role.isManagerOrAbove }

    /// Not caught up with the server yet (waiting for a newer grant, or changes not pulled): the
    /// cached envelopes, each accepted when received, stay visible.
    var isCatchingUpWithNewerKey: Bool {
        if case .waitingForKey = phase { return true }
        return cursor < info.changeSeq
    }

    /// Writes are refused for viewers and while the key state is not trustworthy.
    var isReadOnly: Bool {
        if info.me.role == .viewer || removed { return true }
        switch phase {
        case .waitingForKey, .waitingForAccess, .granterKeyChanged, .keyRolledBack: return true
        default: return currentKey == nil
        }
    }
}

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

    init(context: AccountContext, api: any TermioAPI, cache: SyncCache) {
        self.context = context
        self.api = api
        self.cache = cache
    }

    // MARK: Loading

    /// Rebuilds every vault from the cache (works offline): opens the cached grants, decrypts
    /// items and replays the outbox on top.
    func loadFromCache() {
        guard let records = try? cache.vaultRecords(includeRemoved: true) else { return }
        for record in records {
            guard let info = try? record.decodedInfo(), let vault = Codec.vault(info) else { continue }
            var runtime = VaultRuntime(
                info: info, cursor: record.cursor, localMaxKeyVersion: record.localMaxKeyVersion,
                snapshot: .empty(vault), removed: record.removed, position: record.position
            )
            openCachedGrants(&runtime)
            runtime.phase = runtime.removed ? .error("removed") : (runtime.currentKey == nil ? runtime.phase : .offline)
            runtimes[vault.id] = runtime
            rebuildSnapshot(vault.id)
        }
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

    /// §10: the destination is written (queued) first, then the source is tombstoned, so a
    /// failure leaves a duplicate, never a loss. The outbox pushes in that order.
    public func transfer(_ request: TransferRequest) throws -> [ItemID: ItemID] {
        let source = try snapshot(of: request.source)
        let target = try snapshot(of: request.destination)
        guard let plan = try VaultEdits.transfer(request, source: source, target: target) else { return [:] }
        try requireWritable(request.destination)
        if request.mode == .move { try requireWritable(request.source) }
        try commit(plan.target)
        if let remaining = plan.source { try commit(remaining) }
        return plan.idMap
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
        let pending = (try? cache.outbox(vaultId: vault.rawValue).count) ?? 0
        return VaultSyncStatus(
            phase: runtime.phase, pendingChanges: pending, readOnly: runtime.isReadOnly, lastSyncedAt: runtime.lastSyncedAt,
            showsStaleItems: runtime.phase == .waitingForKey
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
        let wasWaiting = runtimes[vault]?.phase == .waitingForKey
        runtimes[vault]?.phase = phase
        if phase == .synced { runtimes[vault]?.lastSyncedAt = Date() }
        post(.statusChanged(vault))
        if wasWaiting || phase == .waitingForKey { notifyChange(vault) }
    }

    // MARK: Writes

    func requireWritable(_ vault: VaultID) throws {
        guard let runtime = runtimes[vault], !runtime.removed else { throw VaultRepositoryError.vaultNotFound(vault) }
        if runtime.info.me.role == .viewer { throw VaultRepositoryError.readOnly(vault) }
        if case .waitingForKey = runtime.phase { throw SyncError.waitingForKey(vault) }
        if runtime.isReadOnly { throw SyncError.readOnly(vault) }
    }

    /// Diffs the new snapshot against the current one and seals every changed item into the
    /// outbox (deletes as tombstones). Then the tag list item follows `snapshot.tags`.
    func commit(_ newSnapshot: VaultSnapshot) throws {
        let vault = newSnapshot.vault.id
        try requireWritable(vault)
        guard let old = runtimes[vault]?.snapshot else { return }
        var updated = newSnapshot
        for write in VaultEdits.diff(old, updated) { try enqueue(vault: vault, itemId: write.id, document: write.document) }
        for write in VaultEdits.reconcileTagList(&updated, previous: old) {
            try enqueue(vault: vault, itemId: write.id, document: write.document)
        }
        runtimes[vault]?.snapshot = updated
        notifyChange(vault)
        schedulePush()
    }

    /// Seals and queues one write. A delete of an item the server never saw just drops it.
    func enqueue(vault: VaultID, itemId: ItemID, document: ItemCodec.Document?) throws {
        guard let runtime = runtimes[vault], let key = runtime.currentKey else { throw SyncError.vaultKeyUnavailable(vault) }
        let server = try cache.item(vaultId: vault.rawValue, itemId: itemId.string)
        let existing = try cache.outboxEntry(vaultId: vault.rawValue, itemId: itemId.string)
        if document == nil, server == nil || server?.deleted == true {
            if let id = existing?.id { try cache.deleteOutbox(id: id) }
            return
        }
        let cipher = try ItemCipher(vaultId: Codec.vaultObjectId(vault), vaultKey: key)
        let blob = try document.map { try ItemCodec.seal($0, itemId: itemId, cipher: cipher) }
        try cache.enqueue(
            vaultId: vault.rawValue, itemId: itemId.string, baseRev: server?.rev ?? 0, keyVersion: key.keyVersion, blob: blob
        )
    }

    // MARK: Snapshot building

    /// Recomputes a vault's snapshot from the sealed cache: server envelopes, then the outbox.
    func rebuildSnapshot(_ vault: VaultID) {
        guard let runtime = runtimes[vault] else { return }
        var documents: [ItemID: ItemCodec.Document] = [:]
        // A pending member has no grant and is shown nothing ("Waiting for access").
        if runtime.info.me.state != .pending, let objectId = try? Codec.vaultObjectId(vault) {
            // Cached envelopes were checked when they were received (§8.4). While a newer key
            // version is being caught up with (waiting for the grant, or the re-sealed items not
            // pulled yet) they stay visible, read-only and marked stale; once caught up, any
            // envelope older than the current version is stale and hidden.
            let floor = runtime.isCatchingUpWithNewerKey ? 0 : max(runtime.info.keyVersion, runtime.localMaxKeyVersion)
            for record in (try? cache.items(vaultId: vault.rawValue)) ?? [] where !record.deleted {
                guard let itemId = ItemID(string: record.itemId), let blob = record.blob,
                      record.keyVersion >= floor, record.keyVersion <= runtime.localMaxKeyVersion,
                      let key = runtime.keys[record.keyVersion] else { continue }
                let cipher = ItemCipher(vaultId: objectId, vaultKey: key)
                if let document = try? ItemCodec.open(blob, itemId: itemId, keyVersion: record.keyVersion, cipher: cipher) {
                    documents[itemId] = document
                }
            }
            for entry in (try? cache.outbox(vaultId: vault.rawValue)) ?? [] {
                guard let itemId = ItemID(string: entry.itemId) else { continue }
                guard let blob = entry.blob else {
                    documents[itemId] = nil
                    continue
                }
                guard let key = runtime.keys[entry.keyVersion] else { continue }
                let cipher = ItemCipher(vaultId: objectId, vaultKey: key)
                if let document = try? ItemCodec.open(blob, itemId: itemId, keyVersion: entry.keyVersion, cipher: cipher) {
                    documents[itemId] = document
                }
            }
        }
        runtimes[vault]?.snapshot = VaultEdits.makeSnapshot(vault: runtime.snapshot.vault, documents: documents)
    }
}
