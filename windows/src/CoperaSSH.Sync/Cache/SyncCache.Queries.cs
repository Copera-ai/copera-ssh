using System.Text.Json;
using CoperaSSH.Api;
using CoperaSSH.Crypto;
using Microsoft.Data.Sqlite;

namespace CoperaSSH.Sync;

internal sealed partial class SyncCache
{
    private const string AccountKeyName = "account";

    private const string RecoveryKeyName = "recoveryKey";

    private const string SignInName = "signIn";

    private const string ItemColumns = "itemId, rev, seq, keyVersion, blob, unreadable, readableKeyVersion, readableBlob";

    private const string OutboxColumns =
        "id, vaultId, itemId, baseRev, keyVersion, blob, edits, state, behind, baseKeyVersion, baseBlob, yields";

    internal byte[]? GetMeta(string key) =>
        Query("SELECT value FROM meta WHERE key = $key", row => row.GetFieldValue<byte[]>(0), ("$key", key)).SingleOrDefault();

    internal void SetMeta(string key, byte[] value) =>
        Execute("INSERT OR REPLACE INTO meta (key, value) VALUES ($key, $value)", ("$key", key), ("$value", value));

    /// <summary><c>null</c> also when it does not decode: the next online start writes it again.</summary>
    internal AccountMeta? GetAccount()
    {
        try
        {
            return GetMeta(AccountKeyName) is { } json ? JsonSerializer.Deserialize(json, CacheJsonContext.Default.AccountMeta) : null;
        }
        catch (JsonException)
        {
            return null;
        }
    }

    internal void SaveAccount(AccountMeta account) =>
        SetMeta(AccountKeyName, JsonSerializer.SerializeToUtf8Bytes(account, CacheJsonContext.Default.AccountMeta));

    /// <summary>
    /// A sign-in began, and it is not known yet that it is the member this cache belongs to: do not open it with that sign-in.
    /// </summary>
    internal bool IsSignInUnchecked
    {
        get => GetMeta(SignInName) is not null;
        set
        {
            if (value)
            {
                SetMeta(SignInName, [1]);
            }
            else
            {
                Execute("DELETE FROM meta WHERE key = $key", ("$key", SignInName));
            }
        }
    }

    internal RecoveryChange? GetRecoveryChange() =>
        GetMeta(RecoveryKeyName) is { } json ? JsonSerializer.Deserialize(json, CacheJsonContext.Default.RecoveryChange) : null;

    internal void SaveRecoveryChange(RecoveryChange change) =>
        SetMeta(RecoveryKeyName, JsonSerializer.SerializeToUtf8Bytes(change, CacheJsonContext.Default.RecoveryChange));

    internal void DeleteRecoveryChange() => Execute("DELETE FROM meta WHERE key = $key", ("$key", RecoveryKeyName));

    /// <summary>Removed ones too. One that does not decode is left out: the next refresh writes it again.</summary>
    internal IReadOnlyList<VaultRecord> GetVaults() =>
    [
        .. Query(
            """
            SELECT info, cursor, COALESCE(highest, 0), removed, position FROM vaults LEFT JOIN keyVersions ON vaultId = id
            ORDER BY position, id
            """,
            row => ApiJson.TryDecode<ApiVault>(row.GetFieldValue<byte[]>(0)) is { } info
                ? new VaultRecord(info, row.GetInt64(1), row.GetInt64(2), row.GetBoolean(3), row.GetInt32(4))
                : null).OfType<VaultRecord>(),
    ];

    /// <summary>All but its highest key version, which <see cref="SaveGrant"/> raises.</summary>
    internal void SaveVault(VaultRecord vault) => Execute(
        """
        INSERT OR REPLACE INTO vaults (id, info, cursor, removed, position) VALUES ($id, $info, $cursor, $removed, $position)
        """,
        ("$id", vault.Info.Id), ("$info", ApiJson.Encode(vault.Info)), ("$cursor", vault.Cursor), ("$removed", vault.Removed),
        ("$position", vault.Position));

    /// <summary>
    /// With what is kept for it, unsent changes included. The pins and the highest key version belong to the vault id and stay
    /// for when it is listed again (§6.4, §7.5): only <see cref="Wipe"/> deletes them.
    /// </summary>
    internal void DeleteVault(ObjectId vaultId) => InTransaction(() =>
    {
        Execute("DELETE FROM vaults WHERE id = $vaultId", ("$vaultId", vaultId));
        foreach (var table in (string[])["grants", "items", "outbox", "kept", "sent"])
        {
            DeleteFrom(table, vaultId);
        }
    });

    /// <summary>
    /// The user lost the vault: its items go, and its unsent changes are kept with the versions they were made on. False when
    /// there are none, and then nothing of it is left.
    /// </summary>
    internal bool CloseVault(VaultRecord vault)
    {
        var vaultId = vault.Info.Id;
        var isKept = false;
        InTransaction(() =>
        {
            foreach (var entry in GetOutbox(vaultId))
            {
                var source = entry.IsBehind ? entry.Base : GetItem(vaultId, entry.ItemId)?.Readable;
                Execute(
                    """
                    INSERT INTO kept (vaultId, itemId, keyVersion, blob, baseKeyVersion, baseBlob)
                    VALUES ($vaultId, $itemId, $keyVersion, $blob, $baseKeyVersion, $baseBlob)
                    """,
                    ("$vaultId", vaultId), ("$itemId", entry.ItemId), ("$keyVersion", entry.KeyVersion), ("$blob", entry.Blob),
                    ("$baseKeyVersion", source?.KeyVersion), ("$baseBlob", source?.Blob));
            }

            isKept = GetKept(vaultId).Count > 0;
            if (!isKept)
            {
                DeleteVault(vaultId);
                return;
            }

            foreach (var table in (string[])["items", "outbox", "sent"])
            {
                DeleteFrom(table, vaultId);
            }

            SaveVault(vault);
        });
        return isKept;
    }

    /// <summary>The newest grant this device ever opened for this vault id (§6.4); 0 for none.</summary>
    internal long GetHighestKeyVersion(ObjectId vaultId) => Query(
        "SELECT highest FROM keyVersions WHERE vaultId = $vaultId", row => row.GetInt64(0), ("$vaultId", vaultId)).SingleOrDefault();

    /// <summary>Every key version this device ever opened, oldest first.</summary>
    internal IReadOnlyList<GrantRecord> GetGrants(ObjectId vaultId) =>
    [
        .. Query(
            "SELECT grant, pinKind, pin FROM grants WHERE vaultId = $vaultId ORDER BY keyVersion",
            row => ApiJson.TryDecode<ApiVaultGrant>(row.GetFieldValue<byte[]>(0)) is { } grant
                ? new GrantRecord(grant, row.IsDBNull(1) ? null : new PinRecord(Pin.ParseKind(row.GetString(1)), row.GetFieldValue<byte[]>(2)))
                : null,
            ("$vaultId", vaultId)).OfType<GrantRecord>(),
    ];

    /// <summary>An accepted grant, which raises the highest key version.</summary>
    internal void SaveGrant(GrantRecord record, ObjectId vaultId) => InTransaction(() =>
    {
        Execute(
            """
            INSERT OR REPLACE INTO grants (vaultId, keyVersion, grant, pinKind, pin) VALUES ($vaultId, $keyVersion, $grant, $pinKind, $pin)
            """,
            ("$vaultId", vaultId), ("$keyVersion", record.Grant.KeyVersion), ("$grant", ApiJson.Encode(record.Grant)),
            ("$pinKind", record.Pin is null ? null : Pin.NameOf(record.Pin.Kind)), ("$pin", record.Pin?.Pin));
        Execute(
            """
            INSERT INTO keyVersions (vaultId, highest) VALUES ($vaultId, $keyVersion)
            ON CONFLICT (vaultId) DO UPDATE SET highest = MAX(highest, excluded.highest)
            """,
            ("$vaultId", vaultId), ("$keyVersion", record.Grant.KeyVersion));
    });

    internal PinRecord? GetPin(ObjectId vaultId, ObjectId subjectId) => Query(
        "SELECT kind, pin FROM pins WHERE vaultId = $vaultId AND subjectId = $subjectId",
        row => new PinRecord(Pin.ParseKind(row.GetString(0)), row.GetFieldValue<byte[]>(1)),
        ("$vaultId", vaultId), ("$subjectId", subjectId)).SingleOrDefault();

    internal void SavePin(ObjectId vaultId, ObjectId subjectId, PinRecord pin) => Execute(
        "INSERT OR REPLACE INTO pins (vaultId, subjectId, kind, pin) VALUES ($vaultId, $subjectId, $kind, $pin)",
        ("$vaultId", vaultId), ("$subjectId", subjectId), ("$kind", Pin.NameOf(pin.Kind)), ("$pin", pin.Pin));

    internal void DeletePin(ObjectId vaultId, ObjectId subjectId) => Execute(
        "DELETE FROM pins WHERE vaultId = $vaultId AND subjectId = $subjectId", ("$vaultId", vaultId), ("$subjectId", subjectId));

    internal IReadOnlyList<ItemRecord> GetItems(ObjectId vaultId) =>
        Query($"SELECT {ItemColumns} FROM items WHERE vaultId = $vaultId ORDER BY itemId", ReadItem, ("$vaultId", vaultId));

    internal ItemRecord? GetItem(ObjectId vaultId, ItemId itemId) => Query(
        $"SELECT {ItemColumns} FROM items WHERE vaultId = $vaultId AND itemId = $itemId", ReadItem,
        ("$vaultId", vaultId), ("$itemId", itemId)).SingleOrDefault();

    internal void SaveItem(ObjectId vaultId, ItemRecord item) => Execute(
        $"""
        INSERT OR REPLACE INTO items (vaultId, {ItemColumns})
        VALUES ($vaultId, $itemId, $rev, $seq, $keyVersion, $blob, $unreadable, $readableKeyVersion, $readableBlob)
        """,
        ("$vaultId", vaultId), ("$itemId", item.Id), ("$rev", item.Rev), ("$seq", item.Seq), ("$keyVersion", item.KeyVersion),
        ("$blob", item.Blob), ("$unreadable", item.IsUnreadable), ("$readableKeyVersion", item.LastReadable?.KeyVersion),
        ("$readableBlob", item.LastReadable?.Blob));

    /// <summary>Those with a change waiting are left out: the change says what becomes of them.</summary>
    internal IReadOnlyList<ItemRecord> GetUnreadableItems(ObjectId vaultId) => Query(
        $"""
        SELECT {ItemColumns} FROM items WHERE vaultId = $vaultId AND unreadable = 1
            AND itemId NOT IN (SELECT itemId FROM outbox WHERE vaultId = $vaultId) ORDER BY itemId
        """,
        ReadItem, ("$vaultId", vaultId));

    internal void DeleteItem(ObjectId vaultId, ItemId itemId) =>
        Execute("DELETE FROM items WHERE vaultId = $vaultId AND itemId = $itemId", ("$vaultId", vaultId), ("$itemId", itemId));

    internal void DeleteItems(ObjectId vaultId) => DeleteFrom("items", vaultId);

    /// <summary>In creation order.</summary>
    internal IReadOnlyList<OutboxRecord> GetOutbox(ObjectId vaultId) =>
        Query($"SELECT {OutboxColumns} FROM outbox WHERE vaultId = $vaultId ORDER BY id", ReadOutbox, ("$vaultId", vaultId));

    internal OutboxRecord? GetOutboxEntry(ObjectId vaultId, ItemId itemId) => Query(
        $"SELECT {OutboxColumns} FROM outbox WHERE vaultId = $vaultId AND itemId = $itemId", ReadOutbox,
        ("$vaultId", vaultId), ("$itemId", itemId)).SingleOrDefault();

    /// <summary>
    /// The oldest pending entry created after <paramref name="rowId"/>. The delete of a moved item is left out until the server
    /// has the whole move at its destination (docs/E2E.md §10).
    /// </summary>
    internal OutboxRecord? NextPending(long rowId) => Query(
        $"""
        SELECT {OutboxColumns} FROM outbox WHERE state = $state AND id > $rowId AND (blob IS NOT NULL OR NOT EXISTS (
            SELECT 1 FROM moves WHERE moves.vaultId = outbox.vaultId AND moves.itemId = outbox.itemId AND removed = 1)) ORDER BY id LIMIT 1
        """,
        ReadOutbox,
        ("$state", OutboxState.Pending), ("$rowId", rowId)).SingleOrDefault();

    /// <summary>Every change the server does not have: waiting, refused or kept.</summary>
    internal int CountUnsent(ObjectId? vaultId = null) => Query(
        """
        SELECT (SELECT COUNT(*) FROM outbox WHERE $vaultId IS NULL OR vaultId = $vaultId)
            + (SELECT COUNT(*) FROM kept WHERE $vaultId IS NULL OR vaultId = $vaultId)
        """,
        row => row.GetInt32(0), ("$vaultId", vaultId)).Single();

    /// <summary>Those that are not sent by themselves.</summary>
    internal int CountRefused(ObjectId vaultId) => Query(
        """
        SELECT (SELECT COUNT(*) FROM outbox WHERE vaultId = $vaultId AND state <> $pending)
            + (SELECT COUNT(*) FROM kept WHERE vaultId = $vaultId)
        """,
        row => row.GetInt32(0), ("$vaultId", vaultId), ("$pending", OutboxState.Pending)).Single();

    /// <summary>In creation order.</summary>
    internal IReadOnlyList<KeptRecord> GetKept(ObjectId vaultId) => Query(
        "SELECT id, itemId, keyVersion, blob, baseKeyVersion, baseBlob FROM kept WHERE vaultId = $vaultId ORDER BY id",
        row => new KeptRecord(row.GetInt64(0), ItemId.Parse(row.GetString(1)), ReadVersion(row, 2), ReadVersion(row, 4)),
        ("$vaultId", vaultId));

    internal void DeleteKept(long rowId) => Execute("DELETE FROM kept WHERE id = $id", ("$id", rowId));

    /// <summary>
    /// Before a version goes out: until an answer or a pull settles it, the server may have it (§8.5). False when the same
    /// version went out before.
    /// </summary>
    internal bool AddSent(ObjectId vaultId, ItemId itemId, SealedVersion version) => Execute(
        "INSERT OR IGNORE INTO sent (vaultId, itemId, keyVersion, blob) VALUES ($vaultId, $itemId, $keyVersion, $blob)",
        ("$vaultId", vaultId), ("$itemId", itemId), ("$keyVersion", version.KeyVersion), ("$blob", version.Blob)) > 0;

    internal IReadOnlyList<SealedVersion> GetSent(ObjectId vaultId, ItemId itemId) => Query(
        "SELECT keyVersion, blob FROM sent WHERE vaultId = $vaultId AND itemId = $itemId",
        row => new SealedVersion(row.GetInt64(0), row.GetFieldValue<byte[]>(1)), ("$vaultId", vaultId), ("$itemId", itemId));

    /// <param name="vaultId">The vault.</param>
    /// <param name="itemId">The item.</param>
    /// <param name="blob">One version; <c>null</c> for all.</param>
    internal void DeleteSent(ObjectId vaultId, ItemId itemId, byte[]? blob = null) => Execute(
        "DELETE FROM sent WHERE vaultId = $vaultId AND itemId = $itemId AND ($blob IS NULL OR blob = $blob)",
        ("$vaultId", vaultId), ("$itemId", itemId), ("$blob", blob));

    /// <summary>
    /// Queues a local write. An entry already there for the item is replaced in place: it keeps its position and its base,
    /// which every pull moves. It is taken as made on the current version: the caller merges one that is not.
    /// </summary>
    internal void Enqueue(
        ObjectId vaultId, ItemId itemId, long baseRev, long keyVersion, byte[]? blob, OutboxState state = OutboxState.Pending,
        bool yields = false) => Execute(
        """
        INSERT INTO outbox (vaultId, itemId, baseRev, keyVersion, blob, edits, state, yields)
        VALUES ($vaultId, $itemId, $baseRev, $keyVersion, $blob, 1, $state, $yields)
        ON CONFLICT (vaultId, itemId) DO UPDATE SET keyVersion = excluded.keyVersion, blob = excluded.blob, edits = edits + 1,
            state = excluded.state, yields = excluded.yields, behind = 0, baseKeyVersion = NULL, baseBlob = NULL
        """,
        ("$vaultId", vaultId), ("$itemId", itemId), ("$baseRev", baseRev), ("$keyVersion", keyVersion), ("$blob", blob),
        ("$state", state), ("$yields", yields));

    /// <summary>Does nothing when the entry is gone.</summary>
    internal void UpdateOutbox(OutboxRecord entry) => Execute(
        """
        UPDATE outbox SET baseRev = $baseRev, keyVersion = $keyVersion, blob = $blob, edits = $edits, state = $state, behind = $behind,
            baseKeyVersion = $baseKeyVersion, baseBlob = $baseBlob, yields = $yields WHERE id = $id
        """,
        ("$id", entry.RowId), ("$baseRev", entry.BaseRev), ("$keyVersion", entry.KeyVersion), ("$blob", entry.Blob),
        ("$edits", entry.Edits), ("$state", entry.State), ("$behind", entry.IsBehind), ("$baseKeyVersion", entry.Base?.KeyVersion),
        ("$baseBlob", entry.Base?.Blob), ("$yields", entry.Yields));

    /// <summary>Only the content that was meant: an edit made since goes its own way.</summary>
    internal void SetOutboxState(long rowId, long edits, OutboxState state) => Execute(
        "UPDATE outbox SET state = $state WHERE id = $id AND edits = $edits", ("$id", rowId), ("$edits", edits), ("$state", state));

    internal void DeleteOutbox(long rowId) => Execute("DELETE FROM outbox WHERE id = $id", ("$id", rowId));

    /// <param name="table">One with a <c>vaultId</c> column.</param>
    /// <param name="vaultId">The vault.</param>
    private void DeleteFrom(string table, ObjectId vaultId) => Execute($"DELETE FROM {table} WHERE vaultId = $vaultId", ("$vaultId", vaultId));

    private static ItemRecord ReadItem(SqliteDataReader row) =>
        new(ItemId.Parse(row.GetString(0)), row.GetInt64(1), row.GetInt64(2), row.GetInt64(3), ReadBlob(row, 4))
        {
            IsUnreadable = row.GetBoolean(5),
            LastReadable = ReadVersion(row, 6),
        };

    private static OutboxRecord ReadOutbox(SqliteDataReader row) => new(
        row.GetInt64(0), ObjectId.Parse(row.GetString(1)), ItemId.Parse(row.GetString(2)), row.GetInt64(3), row.GetInt64(4),
        ReadBlob(row, 5), row.GetInt64(6), Enum.Parse<OutboxState>(row.GetString(7)))
    {
        IsBehind = row.GetBoolean(8),
        Base = ReadVersion(row, 9),
        Yields = row.GetBoolean(11),
    };

    /// <summary>A key version and the blob in the column after it.</summary>
    private static SealedVersion? ReadVersion(SqliteDataReader row, int column) =>
        ReadBlob(row, column + 1) is { } blob ? new SealedVersion(row.GetInt64(column), blob) : null;

    private static byte[]? ReadBlob(SqliteDataReader row, int column) => row.IsDBNull(column) ? null : row.GetFieldValue<byte[]>(column);
}
