import CryptoKit
import Foundation
import GRDB
import TermioCore

/// Which items the server does not have as they were saved.
public struct ArrivalReport: Equatable, Sendable {
    /// Queued, or not known because the vault was not pulled yet.
    public var waiting: Set<ItemID> = []
    /// Kept for a person to decide.
    public var refused: Set<ItemID> = []
    /// Neither on the server nor queued.
    public var missing: Set<ItemID> = []
    /// What the account shows of an item now: another value after every change of it, and none for one
    /// that is not there. It tells nothing about what is in the item.
    public var versions: [ItemID: String] = [:]

    public init() {}

    public var isComplete: Bool { waiting.isEmpty && refused.isEmpty && missing.isEmpty }
}

/// Whose a shared vault is and who sees it, as the server says.
public struct VaultStanding: Equatable, Sendable {
    /// This user is the owner of this shared vault.
    public var isOwner: Bool
    /// Someone else is a member, waits to be one, or a person or a team has access.
    public var isShared: Bool
    /// Nothing was ever written to it.
    public var isUntouched: Bool

    public init(isOwner: Bool, isShared: Bool, isUntouched: Bool) {
        self.isOwner = isOwner
        self.isShared = isShared
        self.isUntouched = isUntouched
    }
}

// Moves between vaults (`docs/E2E.md` §10): the source is deleted only once the server has the whole
// move at the destination.
extension SyncedVaultRepository {
    /// A move that ended before the server had it whole.
    struct StoppedMove: Hashable {
        let source: VaultID
        let destination: VaultID
    }

    /// A move deletes the source once the server accepted every item at the destination. If it
    /// refuses one, the source stays: see ``SyncNotification/moveStopped(source:destination:)``.
    public func transfer(_ request: TransferRequest) throws -> [ItemID: ItemID] {
        let source = try snapshot(of: request.source)
        let target = try snapshot(of: request.destination)
        guard let plan = try VaultEdits.transfer(request, source: source, target: target) else { return [:] }
        guard let remaining = plan.source else {
            try commit([plan.target])
            return plan.idMap
        }
        try requireWritable(request.source)
        try commit([plan.target, remaining], before: { db in
            let id = try db.nextMoveId()
            for (from, to) in plan.idMap {
                try self.recordMove(id, from, to, isRemoved: remaining.item(from) == nil, request: request, db: db)
            }
        })
        return plan.idMap
    }

    /// For items copied into the vault from outside the account ("Sign in to sync"): which of them, and
    /// of the vault's tags, the server does not have as they were saved. The originals may be deleted
    /// only once this is complete. Ask again at every `statusChanged`, and in a later run of the app.
    /// Throws `vaultNotFound` when the user has no such vault, or lost it.
    public func arrival(of ids: [ItemID], in vault: VaultID) throws -> ArrivalReport {
        let snapshot = try snapshot(of: vault)
        let isSynced = runtimes[vault]?.phase == .synced
        let tagLists = snapshot.unknown.filter { TagList.isTagList($0.value) }.map(\.key)
        return try cache.read { db in
            let outbox = try db.outbox(vaultId: vault.rawValue)
            let queued = Set(outbox.map(\.itemId))
            let refused = Set(outbox.filter { $0.state != .pending }.map(\.itemId))
                .union(try db.kept(vaultId: vault.rawValue).map(\.itemId))
            var report = ArrivalReport()
            for id in Set(ids).union(tagLists) {
                report.versions[id] = try db.shownVersion(vaultId: vault.rawValue, itemId: id.string)
                if refused.contains(id.string) {
                    report.refused.insert(id)
                } else if queued.contains(id.string) {
                    report.waiting.insert(id)
                } else if try db.item(vaultId: vault.rawValue, itemId: id.string) == nil {
                    // Not known yet, or not there: only a pulled vault can tell.
                    if isSynced { report.missing.insert(id) } else { report.waiting.insert(id) }
                }
            }
            return report
        }
    }

    /// Saves an item from outside the account, but not over anything it does not know: the item has to
    /// be at `version` (``ArrivalReport/versions``; nil: not there). When someone else wrote it before
    /// the server has this one, theirs stays and this one is dropped, never merged.
    /// - Returns: its new version; nil when the item is not at `version`, and nothing was saved.
    public func add(_ item: VaultItem, over version: String?) throws -> String? {
        let (vault, id) = (item.vaultID.rawValue, item.id.string)
        guard try cache.read({ try $0.shownVersion(vaultId: vault, itemId: id) }) == version else { return nil }
        try commit([VaultEdits.saving(item, in: snapshot(of: item.vaultID))], guest: item.id)
        return try cache.read { try $0.shownVersion(vaultId: vault, itemId: id) }
    }

    /// Asks the server, not the cache: for a vault that is about to receive items from outside the
    /// account. Throws when any part of it cannot be read.
    public func standing(of vault: VaultID) async throws -> VaultStanding {
        let info = try await api.vault(id: vault.rawValue)
        let user = context.userId.string
        guard info.id == vault.rawValue, info.kind == .shared, info.ownerId == user, info.me.userId == user, info.me.role == .owner else {
            return VaultStanding(isOwner: false, isShared: true, isUntouched: false)
        }
        let access = try await api.access(vaultId: vault.rawValue)
        let members = try await api.members(vaultId: vault.rawValue)
        let isAlone = info.memberCount == 1 && info.pendingCount == 0 && members.allSatisfy { $0.userId == user }
            && access.allSatisfy { $0.principalType == .user && $0.principalId == user }
        return VaultStanding(isOwner: true, isShared: !isAlone, isUntouched: info.changeSeq == 0)
    }

    private func recordMove( // swiftlint:disable:this function_parameter_count
        _ id: Int64, _ from: ItemID, _ to: ItemID, isRemoved: Bool, request: TransferRequest, db: Database
    ) throws {
        let vault = request.source.rawValue
        var move = MoveRecord(
            moveId: id, vaultId: vault, itemId: from.string, destinationVaultId: request.destination.rawValue,
            destinationItemId: to.string, isRemoved: isRemoved
        )
        if isRemoved, let waiting = try db.outboxEntry(vaultId: vault, itemId: from.string), let edit = waiting.version {
            let base = try waiting.isBehind ? waiting.base : db.item(vaultId: vault, itemId: from.string)?.readable
            (move.keyVersion, move.blob) = (edit.keyVersion, edit.blob)
            (move.baseKeyVersion, move.baseBlob) = (base?.keyVersion, base?.blob)
        }
        try move.insert(db)
    }

    /// The destination does not take an item: the whole move ends, and what it was going to delete
    /// is back as it was. ``show(_:)`` what it returns once the transaction is stored.
    func stopMoves(_ ids: [Int64], db: Database) throws -> Set<StoppedMove> {
        var stopped: Set<StoppedMove> = []
        for move in try db.takeMoves(ids) where move.isRemoved {
            guard let source = VaultID(move.vaultId), let destination = VaultID(move.destinationVaultId),
                  let itemId = ItemID(string: move.itemId), let runtime = runtimes[source], !runtime.removed else { continue }
            if let delete = try db.outboxEntry(vaultId: move.vaultId, itemId: move.itemId), delete.blob == nil {
                try db.deleteOutbox(id: delete.id)
            }
            if let edit = move.edit {
                let server = try db.item(vaultId: move.vaultId, itemId: move.itemId)
                try db.enqueue(
                    vaultId: move.vaultId, itemId: move.itemId, baseRev: server?.rev ?? 0, keyVersion: edit.keyVersion, blob: edit.blob,
                    state: .pending
                )
                if var entry = try db.outboxEntry(vaultId: move.vaultId, itemId: move.itemId) {
                    entry.putBehind(move.base)
                    try mergeAgain(entry, itemId: itemId, runtime: runtime, db: db)
                }
            }
            stopped.insert(StoppedMove(source: source, destination: destination))
        }
        return stopped
    }

    func show(_ stopped: Set<StoppedMove>) {
        for vault in Set(stopped.map(\.source)) { showStored(vault) }
        for move in stopped { post(.moveStopped(source: move.source, destination: move.destination)) }
    }
}

private extension Database {
    /// Taken from the sealed item: the change that waits, or what the server has.
    func shownVersion(vaultId: String, itemId: String) throws -> String? {
        let waiting = try outboxEntry(vaultId: vaultId, itemId: itemId)
        let blob = try waiting == nil ? item(vaultId: vaultId, itemId: itemId)?.blob : waiting?.blob
        return blob.map { Data(SHA256.hash(data: $0)).base64EncodedString() }
    }
}
