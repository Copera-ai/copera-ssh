import Foundation

/// Errors a repository reports. The UI shows them; none of them loses data.
public enum VaultRepositoryError: Error, Equatable, Sendable {
    case vaultNotFound(VaultID)
    case itemNotFound(ItemID)
    /// A `parentID` / `keyID` that is not an item of the right kind in the same vault.
    case invalidReference(ItemID)
    /// Saving the group would make it its own ancestor.
    case cycle(ItemID)
    /// The caller may not write to this vault (Phase 7: `can view` members).
    case readOnly(VaultID)
}

/// What happens to key references when items cross vaults (`docs/E2E.md` §10).
public enum KeyReferencePolicy: Sendable, Equatable {
    /// Copy each referenced key into the destination (new id) and rewrite `keyId`.
    case copyKeys
    /// Remove `keyId` from the transferred items.
    case dropKeys
}

public enum TransferMode: Sendable, Equatable {
    case copy
    /// Copy, then delete the source. Never atomic across vaults: the destination is written first,
    /// so a failure leaves a duplicate, never a loss.
    case move
}

/// A copy or move of items between vaults (or a copy inside one vault).
public struct TransferRequest: Sendable, Equatable {
    public var ids: [ItemID]
    public var source: VaultID
    public var destination: VaultID
    public var mode: TransferMode
    /// Group in the destination that receives the top items; nil = root.
    public var destinationParent: ItemID?
    public var keys: KeyReferencePolicy

    public init(
        ids: [ItemID], from source: VaultID, to destination: VaultID, mode: TransferMode = .copy,
        destinationParent: ItemID? = nil, keys: KeyReferencePolicy = .copyKeys
    ) {
        self.ids = ids
        self.source = source
        self.destination = destination
        self.mode = mode
        self.destinationParent = destinationParent
        self.keys = keys
    }
}

/// A change notification. Observers re-read the snapshot of `vaultID` (nil = the vault list).
public struct VaultChange: Sendable, Equatable {
    public var vaultID: VaultID?
    public init(vaultID: VaultID?) { self.vaultID = vaultID }
}

/// The storage seam. Phase 4 ships `InMemoryVaultRepository`; Phase 7 implements the same
/// protocol over the encrypted GRDB cache and the sync engine. Rules every implementation keeps:
/// - Items are addressed by `(VaultID, ItemID)`; references never cross vaults.
/// - Unknown kinds and unknown fields (`extras`) round-trip untouched.
/// - Removing a group removes its sub-groups; hosts inside them move to the removed group's
///   parent (nothing the user typed is lost by removing a folder).
/// - Removing a key leaves dangling `keyID`s in place; readers treat them as unset.
/// - Tags are a per-vault list that outlives the hosts using them.
public protocol VaultRepository: Sendable {
    func vaults() async -> [Vault]
    func snapshot(of vault: VaultID) async throws -> VaultSnapshot

    /// Creates or replaces an item. Validates references (same vault, right kind, no cycles) and
    /// adds the host's tags to the vault's tag list.
    func save(_ item: VaultItem) async throws
    /// Removes items (see the group rule above). Unknown ids are ignored.
    func remove(_ ids: [ItemID], in vault: VaultID) async throws

    /// Copies or moves items to another vault. Groups carry their whole subtree. Every new item
    /// gets a fresh id; `parentID`s inside the subtree are rewritten, the top items land under
    /// `destinationParent` (nil = root). Returns old id → new id for everything written.
    func transfer(_ request: TransferRequest) async throws -> [ItemID: ItemID]

    func addTag(_ tag: String, in vault: VaultID) async throws
    /// Renames on every host; merging into an existing tag is allowed.
    func renameTag(_ tag: String, to newName: String, in vault: VaultID) async throws
    /// Removes the tag from every host and from the list.
    func deleteTag(_ tag: String, in vault: VaultID) async throws

    /// A stream of changes; each call returns an independent subscription.
    func changes() async -> AsyncStream<VaultChange>
}

extension VaultRepository {
    /// Duplicates a host or group inside its own vault (new id, label suffixed by the caller).
    public func duplicate(_ item: VaultItem) async throws -> VaultItem {
        let copy: VaultItem = switch item {
        case var .host(host):
            { host.id = .random(); host.metadata = ItemMetadata(); return .host(host) }()
        case var .group(group):
            { group.id = .random(); group.metadata = ItemMetadata(); return .group(group) }()
        case var .key(key):
            { key.id = .random(); key.metadata = ItemMetadata(); return .key(key) }()
        case var .knownHost(knownHost):
            { knownHost.id = .random(); knownHost.metadata = ItemMetadata(); return .knownHost(knownHost) }()
        case let .unknown(_, vaultID, document):
            .unknown(id: .random(), vaultID: vaultID, document: document)
        }
        try await save(copy)
        return copy
    }
}
