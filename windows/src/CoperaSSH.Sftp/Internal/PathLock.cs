namespace CoperaSSH.Sftp;

/// <summary>Lets one writer at a time onto a file of a server, over any of the connections to it.</summary>
internal sealed class PathLock : IDisposable
{
    private static readonly Dictionary<(string Server, string Path), Entry> Entries = [];

    private readonly (string Server, string Path) _key;
    private readonly Entry _entry;

    private PathLock((string Server, string Path) key, Entry entry) => (_key, _entry) = (key, entry);

    internal static async Task<PathLock> TakeAsync(string server, string path, CancellationToken cancellationToken)
    {
        // Windows does not tell upper from lower case. Elsewhere two such files merely wait for each other.
        var key = (server, path.ToUpperInvariant());
        Entry? entry;
        lock (Entries)
        {
            if (!Entries.TryGetValue(key, out entry))
            {
                Entries[key] = entry = new Entry();
            }

            entry.Users++;
        }

        try
        {
            await entry.Gate.WaitAsync(cancellationToken).ConfigureAwait(false);
        }
        catch
        {
            Leave(key, entry);
            throw;
        }

        return new PathLock(key, entry);
    }

    public void Dispose()
    {
        _entry.Gate.Release();
        Leave(_key, _entry);
    }

    private static void Leave((string Server, string Path) key, Entry entry)
    {
        lock (Entries)
        {
            if (--entry.Users == 0)
            {
                Entries.Remove(key);
            }
        }
    }

    private sealed class Entry
    {
        internal SemaphoreSlim Gate { get; } = new(1);

        internal int Users { get; set; }
    }
}
