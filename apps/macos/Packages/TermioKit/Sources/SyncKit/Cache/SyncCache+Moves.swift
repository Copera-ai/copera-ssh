import Foundation
import GRDB

// Moves between vaults that the server does not have whole yet (`docs/E2E.md` §10). A row goes away
// once its move is settled.
extension Database {
    /// The server never had the item at the destination.
    private static let isMissing = """
        NOT EXISTS (SELECT 1 FROM items WHERE items.vaultId = moves.destinationVaultId AND items.itemId = moves.destinationItemId)
        """

    func nextMoveId() throws -> Int64 { try Int64.fetchOne(self, sql: "SELECT COALESCE(MAX(moveId), 0) + 1 FROM moves") ?? 1 }

    /// The item waits to be deleted here until its move is done.
    func isMovedAway(vaultId: String, itemId: String) throws -> Bool {
        try Bool.fetchOne(
            self, sql: "SELECT EXISTS (SELECT 1 FROM moves WHERE vaultId = ? AND itemId = ? AND isRemoved)", arguments: [vaultId, itemId]
        ) ?? false
    }

    /// The item is not to be deleted by its move any more.
    func keepMoved(vaultId: String, itemId: String) throws {
        try execute(sql: "UPDATE moves SET isRemoved = 0 WHERE vaultId = ? AND itemId = ?", arguments: [vaultId, itemId])
    }

    /// This user lost the vault the items were moved from: they stay there. The copies at the
    /// destination go on their own.
    func keepMoved(vaultId: String) throws {
        try execute(sql: """
            DELETE FROM outbox WHERE vaultId = :vaultId AND blob IS NULL
                AND itemId IN (SELECT itemId FROM moves WHERE vaultId = :vaultId AND isRemoved)
            """, arguments: ["vaultId": vaultId])
        try execute(sql: "UPDATE moves SET isRemoved = 0 WHERE vaultId = ?", arguments: [vaultId])
    }

    /// The user deleted a moved item at its destination before the server had it: nothing is left to
    /// wait for.
    func forgetMoved(to vaultId: String, itemId: String) throws {
        let moves = try MoveRecord.fetchAll(
            self, sql: "SELECT * FROM moves WHERE destinationVaultId = ? AND destinationItemId = ?", arguments: [vaultId, itemId]
        )
        try execute(sql: "DELETE FROM moves WHERE destinationVaultId = ? AND destinationItemId = ?", arguments: [vaultId, itemId])
        // It may have been moved to that source before.
        for move in moves where move.isRemoved { try forgetMoved(to: move.vaultId, itemId: move.itemId) }
    }

    /// Settles the moves the server has whole: their deletes may go. True when there was one.
    func releaseMoves() throws -> Bool {
        var released = false
        while true {
            let done = try Int64.fetchAll(self, sql: """
                SELECT DISTINCT moveId FROM moves WHERE moveId NOT IN (SELECT moveId FROM moves WHERE \(Self.isMissing))
                """)
            if done.isEmpty { return released }
            released = true
            // Moved twice: the first move ends where the second one did.
            for move in try takeMoves(done) where move.isRemoved { try forgetMoved(to: move.vaultId, itemId: move.itemId) }
        }
    }

    /// The moves that wait for this item, or for any item of the vault.
    func movesWaiting(for vaultId: String, itemId: String? = nil) throws -> [Int64] {
        try Int64.fetchAll(self, sql: """
            SELECT DISTINCT moveId FROM moves
            WHERE destinationVaultId = :vaultId AND (:itemId IS NULL OR destinationItemId = :itemId) AND \(Self.isMissing)
            """, arguments: ["vaultId": vaultId, "itemId": itemId])
    }

    func takeMoves(_ ids: [Int64]) throws -> [MoveRecord] {
        try ids.flatMap { id in
            let moves = try MoveRecord.fetchAll(self, sql: "SELECT * FROM moves WHERE moveId = ? ORDER BY vaultId, itemId", arguments: [id])
            try execute(sql: "DELETE FROM moves WHERE moveId = ?", arguments: [id])
            return moves
        }
    }
}
