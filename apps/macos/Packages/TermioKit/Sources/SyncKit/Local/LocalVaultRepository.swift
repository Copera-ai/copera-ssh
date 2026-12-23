import CryptoKit
import Foundation
import GRDB
import TermioCore
import VaultCrypto

/// Why the local vaults could not be opened. Nothing is ever wiped automatically.
public enum LocalVaultError: Error, Equatable, Sendable, LocalizedError {
    /// The database holds vaults but the keychain has no key for them (keychain reset, another
    /// Mac user, restored backup).
    case keyMissing
    /// The keychain key does not open the database (another profile's key, or tampering).
    case keyMismatch
    /// The database could not be read.
    case unreadable

    public var errorDescription: String? {
        switch self {
        case .keyMissing: "The key that protects the vaults on this Mac is missing, so they cannot be opened."
        case .keyMismatch: "The vaults on this Mac cannot be opened with this Mac's key."
        case .unreadable: "The vaults on this Mac could not be read."
        }
    }
}

/// `VaultRepository` for "Use without an account": vaults stay on this Mac, encrypted at rest
/// with a random local key kept in the keychain, in the same cache format as the synced cache
/// (`local.sqlite`: sealed items, `docs/E2E.md` §8.3–§8.4 sealing with the local key as VK). The
/// vault list itself is sealed too. Same TermioCore edit rules as every repository; no network.
public actor LocalVaultRepository: VaultRepository {
    private let cache: SyncCache
    private let keyStore: any LocalVaultKeyStore
    private let directory: URL?
    private let key: VaultKey
    private var order: [VaultID] = []
    private var snapshots: [VaultID: VaultSnapshot] = [:]
    private var subscribers: [UUID: AsyncStream<VaultChange>.Continuation] = [:]

    /// Item context of the sealed vault list (all-zero vault and item ids).
    private static let listVaultId = try! ObjectId(bytes: Data(count: 12)) // swiftlint:disable:this force_try
    private static let listItemId = ItemID(bytes: [UInt8](repeating: 0, count: 16))! // swiftlint:disable:this force_unwrapping
    private static let listMetaKey = "localVaults"
    private static let listKind = "localVaultList"

    /// Opens (or creates) the local vaults in `directory` (nil = in memory, for previews).
    /// A new store gets `initialVaults` and a new key; an existing one needs its key
    /// (``LocalVaultError/keyMissing`` / ``LocalVaultError/keyMismatch`` otherwise).
    public init(
        directory: URL? = SyncCache.defaultDirectory(), keyStore: any LocalVaultKeyStore = KeychainLocalVaultKeyStore(),
        initialVaults: [Vault] = [Vault(id: .random(), name: "Personal", kind: .personal)]
    ) throws {
        do {
            cache = try directory.map { try SyncCache(directory: $0, fileName: SyncCache.localFileName) } ?? SyncCache()
        } catch {
            throw LocalVaultError.unreadable
        }
        self.keyStore = keyStore
        self.directory = directory
        let sealedList = try? cache.metaValue(Self.listMetaKey)
        if let stored = try keyStore.loadKey() {
            guard let vaultKey = try? VaultKey(bytes: stored, keyVersion: 1) else { throw LocalVaultError.keyMismatch }
            key = vaultKey
        } else {
            guard sealedList == nil else { throw LocalVaultError.keyMissing }
            let bytes = SystemRandom().bytes(VaultCrypto.keySize)
            key = try VaultKey(bytes: bytes, keyVersion: 1)
            try keyStore.saveKey(bytes)
        }
        if let sealedList {
            let vaults = try Self.openList(sealedList, key: key)
            order = vaults.map(\.id)
            for vault in vaults { snapshots[vault.id] = try Self.load(vault, cache: cache, key: key) }
        } else {
            order = initialVaults.map(\.id)
            for vault in initialVaults { snapshots[vault.id] = .empty(vault) }
            try Self.saveList(initialVaults, cache: cache, key: key)
        }
    }

    // MARK: VaultRepository

    public func vaults() -> [Vault] { order.compactMap { snapshots[$0]?.vault } }

    public func snapshot(of vault: VaultID) throws -> VaultSnapshot {
        guard let snapshot = snapshots[vault] else { throw VaultRepositoryError.vaultNotFound(vault) }
        return snapshot
    }

    public func save(_ item: VaultItem) throws { try commit(VaultEdits.saving(item, in: snapshot(of: item.vaultID))) }

    public func remove(_ ids: [ItemID], in vault: VaultID) throws { try commit(VaultEdits.removing(ids, from: snapshot(of: vault))) }

    public func addTag(_ tag: String, in vault: VaultID) throws { try commit(VaultEdits.addingTag(tag, to: snapshot(of: vault))) }

    public func renameTag(_ tag: String, to newName: String, in vault: VaultID) throws {
        guard let renamed = try VaultEdits.renamingTag(tag, to: newName, in: snapshot(of: vault)) else { return }
        try commit(renamed)
    }

    public func deleteTag(_ tag: String, in vault: VaultID) throws { try commit(VaultEdits.deletingTag(tag, in: snapshot(of: vault))) }

    public func transfer(_ request: TransferRequest) throws -> [ItemID: ItemID] {
        guard let plan = try VaultEdits.transfer(request, source: snapshot(of: request.source), target: snapshot(of: request.destination))
        else { return [:] }
        try commit(plan.target)
        if let remaining = plan.source { try commit(remaining) }
        return plan.idMap
    }

    public func changes() -> AsyncStream<VaultChange> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: VaultChange.self, bufferingPolicy: .bufferingNewest(16))
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        return stream
    }

    private func unsubscribe(_ id: UUID) { subscribers[id] = nil }

    private func notify(_ vault: VaultID?) {
        for continuation in subscribers.values { continuation.yield(VaultChange(vaultID: vault)) }
    }

    /// Another value every time an item is saved with other content, and the same one after a
    /// relaunch. It is taken from the sealed item, so it tells nothing about what is in it.
    public func itemVersions(in vault: VaultID) throws -> [ItemID: String] {
        try cache.items(vaultId: vault.rawValue).reduce(into: [:]) { versions, record in
            guard let id = ItemID(string: record.itemId), let blob = record.blob, !record.deleted else { return }
            versions[id] = Data(SHA256.hash(data: blob)).base64EncodedString()
        }
    }

    // MARK: Vaults

    public func addVault(_ vault: Vault) throws {
        guard snapshots[vault.id] == nil else { return }
        snapshots[vault.id] = .empty(vault)
        order.append(vault.id)
        try Self.saveList(vaults(), cache: cache, key: key)
        notify(nil)
    }

    public func renameVault(_ vault: VaultID, to name: String) throws {
        guard snapshots[vault] != nil else { throw VaultRepositoryError.vaultNotFound(vault) }
        snapshots[vault]?.vault.name = name
        try Self.saveList(vaults(), cache: cache, key: key)
        notify(nil)
    }

    /// Deletes a vault and its items.
    public func deleteVault(_ vault: VaultID) throws {
        try cache.writer.write { db in try db.execute(sql: "DELETE FROM items WHERE vaultId = ?", arguments: [vault.rawValue]) }
        snapshots[vault] = nil
        order.removeAll { $0 == vault }
        try Self.saveList(vaults(), cache: cache, key: key)
        notify(nil)
    }

    /// After "Sign in to sync" copied everything into the account: deletes the database files
    /// and the local key. The repository is empty and unusable afterwards.
    public func wipe() throws {
        try cache.wipe()
        if let directory { SyncCache.deleteFiles(in: directory, fileName: SyncCache.localFileName) }
        try keyStore.deleteKey()
        snapshots = [:]
        order = []
        notify(nil)
    }

    /// "Start over" when the store cannot be opened (``LocalVaultError``): deletes the local
    /// database and key without opening them. Only on the user's explicit request.
    public static func deleteStore(
        directory: URL? = SyncCache.defaultDirectory(), keyStore: any LocalVaultKeyStore = KeychainLocalVaultKeyStore()
    ) throws {
        if let directory { SyncCache.deleteFiles(in: directory, fileName: SyncCache.localFileName) }
        try keyStore.deleteKey()
    }

    // MARK: Persistence

    private func commit(_ newSnapshot: VaultSnapshot) throws {
        let vault = newSnapshot.vault.id
        guard let old = snapshots[vault] else { throw VaultRepositoryError.vaultNotFound(vault) }
        var updated = newSnapshot
        let writes = VaultEdits.diff(old, updated) + VaultEdits.reconcileTagList(&updated, previous: old)
        let cipher = try ItemCipher(vaultId: Codec.vaultObjectId(vault), vaultKey: key)
        let records = try writes.map { write -> (String, ItemRecord?) in
            guard let document = write.document else { return (write.id.string, nil) }
            let blob = try ItemCodec.seal(document, itemId: write.id, cipher: cipher)
            return (write.id.string, ItemRecord(
                vaultId: vault.rawValue, itemId: write.id.string, rev: 0, seq: 0, keyVersion: key.keyVersion, blob: blob, deleted: false
            ))
        }
        try cache.writer.write { db in
            for (itemId, record) in records {
                if let record {
                    try record.save(db)
                } else {
                    try db.execute(sql: "DELETE FROM items WHERE vaultId = ? AND itemId = ?", arguments: [vault.rawValue, itemId])
                }
            }
        }
        try cache.restrictPermissions()
        snapshots[vault] = updated
        notify(vault)
    }

    private static func load(_ vault: Vault, cache: SyncCache, key: VaultKey) throws -> VaultSnapshot {
        let cipher = try ItemCipher(vaultId: Codec.vaultObjectId(vault.id), vaultKey: key)
        var documents: [ItemID: ItemCodec.Document] = [:]
        for record in try cache.items(vaultId: vault.id.rawValue) where !record.deleted {
            guard let itemId = ItemID(string: record.itemId), let blob = record.blob else { continue }
            do {
                documents[itemId] = try ItemCodec.open(blob, itemId: itemId, keyVersion: record.keyVersion, cipher: cipher)
            } catch {
                throw LocalVaultError.keyMismatch
            }
        }
        return VaultEdits.makeSnapshot(vault: vault, documents: documents)
    }

    private struct ListEntry: Codable {
        var id: VaultID
        var name: String
        var kind: Vault.Kind
    }

    private static func saveList(_ vaults: [Vault], cache: SyncCache, key: VaultKey) throws {
        let entries = try vaults.map { vault -> TermioCore.JSONValue in
            let data = try JSONEncoder().encode(ListEntry(id: vault.id, name: vault.name, kind: vault.kind))
            return try JSONDecoder().decode(TermioCore.JSONValue.self, from: data)
        }
        let document: ItemCodec.Document = ["kind": .string(listKind), "vaults": .array(entries)]
        let blob = try ItemCodec.seal(document, itemId: listItemId, cipher: ItemCipher(vaultId: listVaultId, vaultKey: key))
        try cache.setMetaValue(listMetaKey, blob)
        try cache.restrictPermissions()
    }

    private static func openList(_ blob: Data, key: VaultKey) throws -> [Vault] {
        let document: ItemCodec.Document
        do {
            document = try ItemCodec.open(blob, itemId: listItemId, keyVersion: key.keyVersion, cipher: ItemCipher(vaultId: listVaultId, vaultKey: key))
        } catch {
            throw LocalVaultError.keyMismatch
        }
        guard case let .array(entries)? = document["vaults"] else { throw LocalVaultError.unreadable }
        return try entries.map { entry in
            let data = try JSONEncoder().encode(entry)
            let decoded = try JSONDecoder().decode(ListEntry.self, from: data)
            return Vault(id: decoded.id, name: decoded.name, kind: decoded.kind)
        }
    }
}
