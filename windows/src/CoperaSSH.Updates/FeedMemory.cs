namespace CoperaSSH.Updates;

/// <summary>
/// The newest signed feed this computer has seen, kept in the app's data. An older one, though genuine, is not believed
/// again, so a withdrawn version stays withdrawn; and an update that waits can be verified without a connection. The file is
/// verified each time it is read: missing, damaged or not ours counts as none. Safe from any thread.
/// </summary>
internal sealed class FeedMemory(string? path, string publicKey, string channel, Action<string>? log)
{
    private readonly Lock _gate = new();
    private SignedFeed? _newest;
    private bool _isLoaded;

    public SignedFeed? Newest
    {
        get
        {
            lock (_gate)
            {
                if (!_isLoaded)
                {
                    _isLoaded = true;
                    _newest = Load();
                }

                return _newest;
            }
        }
    }

    /// <summary>Takes a feed that was just read, and answers the one to believe.</summary>
    public SignedFeed Remember(SignedFeed feed)
    {
        lock (_gate)
        {
            if (Newest is { } known && known.Release >= feed.Release)
            {
                if (known.Release > feed.Release)
                {
                    log?.Invoke($"updates: ignored an older feed ({feed.Release}, known {known.Release})");
                }

                return known;
            }

            _newest = feed;
            Save(feed);
            return feed;
        }
    }

    private SignedFeed? Load()
    {
        try
        {
            return path is not null && File.Exists(path) ? SignedFeed.Read(File.ReadAllBytes(path), publicKey, channel) : null;
        }
        catch (Exception error)
        {
            log?.Invoke($"updates: the remembered feed is not usable: {error.GetType().Name}");
            return null;
        }
    }

    private void Save(SignedFeed feed)
    {
        if (path is null)
        {
            return;
        }

        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllBytes(path + ".new", feed.File);
            File.Move(path + ".new", path, overwrite: true);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            log?.Invoke($"updates: the feed could not be remembered: {error.GetType().Name}");
        }
    }
}
