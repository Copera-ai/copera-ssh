using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

// Moves between vaults that the server does not have whole yet (docs/E2E.md §10). A row goes away once its move is settled.
internal sealed partial class SyncCache
{
    private const string MoveColumns =
        "id, vaultId, itemId, destinationVaultId, destinationItemId, removed, keyVersion, blob, baseKeyVersion, baseBlob";

    /// <summary>The server never had the item at the destination.</summary>
    private const string IsMissing =
        "NOT EXISTS (SELECT 1 FROM items WHERE items.vaultId = moves.destinationVaultId AND items.itemId = moves.destinationItemId)";

    internal long NextMoveId() => Query("SELECT COALESCE(MAX(id), 0) + 1 FROM moves", row => row.GetInt64(0)).Single();

    internal void AddMove(MoveRecord move) => Execute(
        $"""
        INSERT INTO moves ({MoveColumns}) VALUES ($id, $vaultId, $itemId, $destinationVaultId, $destinationItemId, $removed,
            $keyVersion, $blob, $baseKeyVersion, $baseBlob)
        """,
        ("$id", move.Id), ("$vaultId", move.VaultId), ("$itemId", move.ItemId), ("$destinationVaultId", move.DestinationVaultId),
        ("$destinationItemId", move.DestinationItemId), ("$removed", move.IsRemoved), ("$keyVersion", move.Edit?.KeyVersion),
        ("$blob", move.Edit?.Blob), ("$baseKeyVersion", move.Base?.KeyVersion), ("$baseBlob", move.Base?.Blob));

    /// <summary>The item waits to be deleted here until its move is done.</summary>
    internal bool IsMovedAway(ObjectId vaultId, ItemId itemId) => Query(
        "SELECT 1 FROM moves WHERE vaultId = $vaultId AND itemId = $itemId AND removed = 1 LIMIT 1", row => row.GetInt64(0),
        ("$vaultId", vaultId), ("$itemId", itemId)).Count > 0;

    /// <summary>The item is not to be deleted by its move any more.</summary>
    internal void KeepMoved(ObjectId vaultId, ItemId itemId) => Execute(
        "UPDATE moves SET removed = 0 WHERE vaultId = $vaultId AND itemId = $itemId", ("$vaultId", vaultId), ("$itemId", itemId));

    /// <summary>
    /// The user lost the vault the items were moved from: they stay there. The copies at the destination go on their own.
    /// </summary>
    internal void KeepMoved(ObjectId vaultId)
    {
        Execute(
            """
            DELETE FROM outbox WHERE vaultId = $vaultId AND blob IS NULL
                AND itemId IN (SELECT itemId FROM moves WHERE vaultId = $vaultId AND removed = 1)
            """,
            ("$vaultId", vaultId));
        Execute("UPDATE moves SET removed = 0 WHERE vaultId = $vaultId", ("$vaultId", vaultId));
    }

    /// <summary>The user deleted a moved item at its destination before the server had it: nothing is left to wait for.</summary>
    internal void ForgetMovedTo(ObjectId vaultId, ItemId itemId)
    {
        var sources = Query(
            $"SELECT {MoveColumns} FROM moves WHERE destinationVaultId = $vaultId AND destinationItemId = $itemId", ReadMove,
            ("$vaultId", vaultId), ("$itemId", itemId));
        Execute(
            "DELETE FROM moves WHERE destinationVaultId = $vaultId AND destinationItemId = $itemId", ("$vaultId", vaultId), ("$itemId", itemId));
        foreach (var source in sources.Where(source => source.IsRemoved))
        {
            ForgetMovedTo(source.VaultId, source.ItemId); // It had been moved there before.
        }
    }

    /// <summary>Settles the moves the server has whole: their deletes may go. True when there was one.</summary>
    /// <remarks>
    /// This is final, on purpose. When the user loses the destination vault before the delete went out, the source is deleted all
    /// the same: they moved the item and the server took it, so the move is done, as it would be on a faster connection.
    /// </remarks>
    internal bool ReleaseMoves()
    {
        var released = false;
        InTransaction(() =>
        {
            while (Query(
                $"SELECT DISTINCT id FROM moves WHERE id NOT IN (SELECT id FROM moves WHERE {IsMissing})", row => row.GetInt64(0)) is { Count: > 0 } done)
            {
                released = true;
                foreach (var move in TakeMoves(done).Where(move => move.IsRemoved))
                {
                    ForgetMovedTo(move.VaultId, move.ItemId); // Moved twice: the first move ends where the second one did.
                }
            }
        });
        return released;
    }

    /// <summary>The moves that wait for this item, or for any item of the vault.</summary>
    internal IReadOnlyList<long> GetMovesWaitingFor(ObjectId vaultId, ItemId? itemId = null) => Query(
        $"""
        SELECT DISTINCT id FROM moves WHERE destinationVaultId = $vaultId AND ($itemId IS NULL OR destinationItemId = $itemId) AND {IsMissing}
        """,
        row => row.GetInt64(0), ("$vaultId", vaultId), ("$itemId", itemId));

    internal IReadOnlyList<MoveRecord> TakeMoves(IReadOnlyList<long> ids)
    {
        List<MoveRecord> moves = [];
        foreach (var id in ids)
        {
            moves.AddRange(Query($"SELECT {MoveColumns} FROM moves WHERE id = $id ORDER BY vaultId, itemId", ReadMove, ("$id", id)));
            Execute("DELETE FROM moves WHERE id = $id", ("$id", id));
        }

        return moves;
    }

    private static MoveRecord ReadMove(Microsoft.Data.Sqlite.SqliteDataReader row) => new(
        row.GetInt64(0), ObjectId.Parse(row.GetString(1)), ItemId.Parse(row.GetString(2)), ObjectId.Parse(row.GetString(3)),
        ItemId.Parse(row.GetString(4)), row.GetBoolean(5), ReadVersion(row, 6), ReadVersion(row, 8));
}
