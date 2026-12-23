namespace CoperaSSH.Updates;

/// <summary>The part that needs a real installation, so the service can be tested without one.</summary>
internal interface IUpdateEngine
{
    bool IsInstalled { get; }

    string? CurrentVersion { get; }

    /// <summary>An update an earlier run downloaded and did not install.</summary>
    IUpdatePackage? Pending { get; }

    /// <summary>Null when this is the newest version.</summary>
    Task<IUpdatePackage?> CheckAsync();

    /// <summary>
    /// The feed, read now, still offers this package. False means withdrawn. Throws when the feed cannot be read, also for a
    /// 404: the file is missing for a moment during every publication.
    /// </summary>
    Task<bool> IsListedAsync(IUpdatePackage package);

    /// <summary>Deletes a downloaded package, so that the next launch does not find it pending again.</summary>
    void Discard(IUpdatePackage package);

    Task DownloadAsync(IUpdatePackage package, Action<int> progress);

    /// <summary>Compares the package on disk with the signed feed. Throws <see cref="UpdateRejectedException"/> when it is another one, and <see cref="NoSignedFeedException"/>.</summary>
    void Verify(IUpdatePackage package);

    /// <summary>
    /// Verifies the package once more and starts the updater, which waits for this process to exit (about a minute at most)
    /// before it installs. Throws like <see cref="Verify"/>.
    /// </summary>
    void InstallAfterExit(IUpdatePackage package, bool restart);
}

internal interface IUpdatePackage
{
    string Version { get; }
}
