using CoperaSSH.Crypto;
using Microsoft.Data.Sqlite;

namespace CoperaSSH.Sync;

/// <summary>
/// The encrypted cache (docs/E2E.md §5.1) in one SQLite file: server metadata, sealed grants, pins and items, cursors, and
/// the outbox of sealed local writes. <b>No plaintext item, key or token is ever written here.</b> Safe to call from any
/// thread; every call is synchronous.
/// </summary>
internal sealed partial class SyncCache : IDisposable
{
    internal const string SyncFileName = "sync.sqlite";

    /// <summary>The vaults of this PC only (<see cref="LocalVaultRepository"/>).</summary>
    internal const string LocalFileName = "local.sqlite";

    /// <summary>Not 1 to 3: files with those exist from before the first release, with other tables.</summary>
    internal const int SchemaVersion = 4;

    private const string Schema = """
        CREATE TABLE meta (key TEXT PRIMARY KEY, value BLOB NOT NULL) STRICT;
        CREATE TABLE vaults (id TEXT PRIMARY KEY, info BLOB NOT NULL, cursor INTEGER NOT NULL, removed INTEGER NOT NULL,
            position INTEGER NOT NULL) STRICT;
        CREATE TABLE keyVersions (vaultId TEXT PRIMARY KEY, highest INTEGER NOT NULL) STRICT;
        CREATE TABLE grants (vaultId TEXT NOT NULL, keyVersion INTEGER NOT NULL, grant BLOB NOT NULL, pinKind TEXT, pin BLOB,
            PRIMARY KEY (vaultId, keyVersion)) STRICT;
        CREATE TABLE pins (vaultId TEXT NOT NULL, subjectId TEXT NOT NULL, kind TEXT NOT NULL, pin BLOB NOT NULL,
            PRIMARY KEY (vaultId, subjectId)) STRICT;
        CREATE TABLE items (vaultId TEXT NOT NULL, itemId TEXT NOT NULL, rev INTEGER NOT NULL, seq INTEGER NOT NULL,
            keyVersion INTEGER NOT NULL, blob BLOB, unreadable INTEGER NOT NULL, readableKeyVersion INTEGER, readableBlob BLOB,
            PRIMARY KEY (vaultId, itemId)) STRICT;
        CREATE TABLE outbox (id INTEGER PRIMARY KEY AUTOINCREMENT, vaultId TEXT NOT NULL, itemId TEXT NOT NULL, baseRev INTEGER NOT NULL,
            keyVersion INTEGER NOT NULL, blob BLOB, edits INTEGER NOT NULL, state TEXT NOT NULL, behind INTEGER NOT NULL DEFAULT 0,
            baseKeyVersion INTEGER, baseBlob BLOB, yields INTEGER NOT NULL, UNIQUE (vaultId, itemId)) STRICT;
        CREATE TABLE kept (id INTEGER PRIMARY KEY AUTOINCREMENT, vaultId TEXT NOT NULL, itemId TEXT NOT NULL, keyVersion INTEGER, blob BLOB,
            baseKeyVersion INTEGER, baseBlob BLOB) STRICT;
        CREATE TABLE sent (vaultId TEXT NOT NULL, itemId TEXT NOT NULL, keyVersion INTEGER NOT NULL, blob BLOB NOT NULL,
            UNIQUE (vaultId, itemId, blob)) STRICT;
        CREATE TABLE moves (id INTEGER NOT NULL, vaultId TEXT NOT NULL, itemId TEXT NOT NULL, destinationVaultId TEXT NOT NULL,
            destinationItemId TEXT NOT NULL, removed INTEGER NOT NULL, keyVersion INTEGER, blob BLOB, baseKeyVersion INTEGER, baseBlob BLOB,
            PRIMARY KEY (id, vaultId, itemId)) STRICT;
        CREATE INDEX moveSources ON moves (vaultId, itemId);
        CREATE INDEX moveDestinations ON moves (destinationVaultId, destinationItemId);
        """;

    private readonly Lock _gate = new();
    private readonly SqliteConnection _connection;
    private SqliteTransaction? _transaction;

    /// <param name="directory">Created when missing; <c>null</c> keeps the cache in memory.</param>
    /// <param name="fileName">The file in it.</param>
    /// <exception cref="SyncException">
    /// <see cref="SyncError.CacheUnreadable"/> or <see cref="SyncError.CacheOutdated"/>. The file is left as it is.
    /// </exception>
    internal SyncCache(string? directory = null, string fileName = SyncFileName)
    {
        // Without a pool, so that closing really releases the file and it can be deleted.
        var settings = new SqliteConnectionStringBuilder { DataSource = ":memory:", Pooling = false };
        try
        {
            if (directory is not null)
            {
                Directory.CreateDirectory(directory);
                settings.DataSource = Path.Combine(directory, fileName);
            }

            _connection = new SqliteConnection(settings.ToString());
            _connection.Open();
            Execute("PRAGMA secure_delete = ON");
            Prepare(isCopy: fileName == SyncFileName);
        }
        catch (Exception exception) when (exception is SqliteException or IOException or UnauthorizedAccessException)
        {
            _connection?.Dispose();
            throw new SyncException(SyncError.CacheUnreadable, exception.GetType().Name, exception);
        }
        catch
        {
            _connection?.Dispose();
            throw;
        }
    }

    /// <summary>Deletes a cache nobody has open.</summary>
    internal static void DeleteFiles(string directory, string fileName = SyncFileName)
    {
        foreach (var suffix in (string[])["", "-journal", "-wal", "-shm"])
        {
            File.Delete(Path.Combine(directory, fileName + suffix));
        }
    }

    /// <summary>All or nothing. A call inside another one joins it.</summary>
    internal void InTransaction(Action work)
    {
        lock (_gate)
        {
            if (_transaction is not null)
            {
                work();
                return;
            }

            using var transaction = _connection.BeginTransaction();
            _transaction = transaction;
            try
            {
                work();
                transaction.Commit();
            }
            finally
            {
                _transaction = null;
            }
        }
    }

    /// <summary>Empties every table.</summary>
    internal void Wipe() => InTransaction(() =>
    {
        foreach (var table in (string[])["meta", "vaults", "keyVersions", "grants", "pins", "items", "outbox", "kept", "sent", "moves"])
        {
            Execute($"DELETE FROM {table}");
        }
    });

    public void Dispose()
    {
        lock (_gate)
        {
            _connection.Dispose();
        }
    }

    /// <summary>
    /// Makes the tables of a new file. One of another version is made again only when it is a copy of what the server has, with
    /// nothing in it that was not sent.
    /// </summary>
    private void Prepare(bool isCopy)
    {
        var version = Query("PRAGMA user_version", row => row.GetInt64(0)).Single();
        if (version == SchemaVersion)
        {
            return;
        }

        var tables = Query("SELECT name FROM sqlite_schema WHERE type = 'table' AND name NOT LIKE 'sqlite_%'", row => row.GetString(0));
        if (tables.Count > 0)
        {
            if (!isCopy || version > SchemaVersion || !tables.Contains("outbox"))
            {
                throw new SyncException(SyncError.CacheUnreadable, $"schema {version}");
            }

            var unsent = tables.Where(table => table is "outbox" or "kept")
                .Sum(table => Query($"SELECT COUNT(*) FROM {table}", row => row.GetInt32(0)).Single());
            if (unsent > 0)
            {
                throw new SyncException(SyncError.CacheOutdated, $"schema {version}") { Count = unsent };
            }
        }

        InTransaction(() =>
        {
            foreach (var table in tables)
            {
                Execute($"DROP TABLE \"{table}\"");
            }

            Execute($"{Schema} PRAGMA user_version = {SchemaVersion};");
        });
    }

    private int Execute(string sql, params ReadOnlySpan<(string Name, object? Value)> parameters)
    {
        lock (_gate)
        {
            using var command = Command(sql, parameters);
            return command.ExecuteNonQuery();
        }
    }

    private List<T> Query<T>(string sql, Func<SqliteDataReader, T> read, params ReadOnlySpan<(string Name, object? Value)> parameters)
    {
        lock (_gate)
        {
            using var command = Command(sql, parameters);
            using var reader = command.ExecuteReader();
            List<T> rows = [];
            while (reader.Read())
            {
                rows.Add(read(reader));
            }

            return rows;
        }
    }

    private SqliteCommand Command(string sql, ReadOnlySpan<(string Name, object? Value)> parameters)
    {
        var command = _connection.CreateCommand();
        command.CommandText = sql;
        command.Transaction = _transaction;
        foreach (var (name, value) in parameters)
        {
            command.Parameters.AddWithValue(name, value switch
            {
                null => DBNull.Value,
                ObjectId or ItemId or OutboxState => value.ToString(),
                _ => value,
            });
        }

        return command;
    }
}
