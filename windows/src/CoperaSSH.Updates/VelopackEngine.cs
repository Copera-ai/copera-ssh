using System.Security.Cryptography;
using Velopack;
using Velopack.Locators;
using Velopack.Sources;

namespace CoperaSSH.Updates;

internal sealed class VelopackEngine : IUpdateEngine
{
    /// <summary>The one released channel; also in windows/scripts/lib.sh.</summary>
    internal const string Channel = "win-x64";

    /// <summary>Static, so that nothing closes it before the process ends.</summary>
    private static FileStream? _installing;

    private readonly FeedManager? _manager;
    private readonly FeedMemory _memory;

    /// <param name="feedUrl">The folder of the signed feed and the packages.</param>
    /// <param name="memoryFile">Where the newest feed is remembered; null keeps it only for this run.</param>
    /// <param name="log">Diagnostic lines, without personal data.</param>
    public VelopackEngine(string feedUrl, string? memoryFile, Action<string>? log)
    {
        _memory = new FeedMemory(memoryFile, UpdateKey.Current, Channel, log);
        try
        {
            var manager = new FeedManager(new SignedFeedSource(feedUrl, _memory, UpdateKey.Current), null);
            _manager = manager.IsInstalled ? manager : null;
        }
        catch (Exception error)
        {
            log?.Invoke($"updates unavailable: {error.GetType().Name}");
        }
    }

    internal VelopackEngine(IUpdateSource source, FeedMemory memory, IVelopackLocator locator) =>
        (_manager, _memory) = (new FeedManager(source, locator), memory);

    public bool IsInstalled => _manager is not null;

    public string? CurrentVersion => _manager?.CurrentVersion?.ToString();

    public IUpdatePackage? Pending => _manager?.UpdatePendingRestart is { } asset ? new Package(asset, null) : null;

    public async Task<IUpdatePackage?> CheckAsync() =>
        await Manager.CheckForUpdatesAsync() is { } update ? new Package(update.TargetFullRelease, update) : null;

    public Task<bool> IsListedAsync(IUpdatePackage package) => Manager.IsListedAsync(((Package)package).Asset);

    public void Discard(IUpdatePackage package) => File.Delete(Manager.PathOf(((Package)package).Asset));

    public Task DownloadAsync(IUpdatePackage package, Action<int> progress) =>
        Manager.DownloadUpdatesAsync(((Package)package).Update!, progress);

    public void Verify(IUpdatePackage package)
    {
        using var file = OpenVerified(((Package)package).Asset);
    }

    public void InstallAfterExit(IUpdatePackage package, bool restart)
    {
        var asset = ((Package)package).Asset;
        var file = OpenVerified(asset);
        try
        {
            Manager.WaitExitThenApplyUpdates(asset, silent: true, restart: restart, restartArgs: []);
        }
        catch
        {
            file.Dispose();
            throw;
        }

        // Open until this process ends, and the updater waits for that: until then nobody can change what was verified.
        _installing = file;
    }

    private FeedManager Manager => _manager ?? throw new InvalidOperationException("Not installed by Setup.exe.");

    /// <summary>The package file, which others can only read while it is open: the published one, or one with exactly its files.</summary>
    private FileStream OpenVerified(VelopackAsset package)
    {
        var feed = _memory.Newest ?? throw new NoSignedFeedException();
        var signed = feed.FullPackage(package.Version) ?? throw new UpdateRejectedException("Not in the signed feed.");
        var file = new FileStream(Manager.PathOf(package), FileMode.Open, FileAccess.Read, FileShare.Read);
        try
        {
            if (!SignedFeedSource.IsHash(SHA256.HashData(file), signed.SHA256))
            {
                file.Position = 0;
                if (feed.ContentsOf(package.Version) is not { } contents || PackageContents.Digest(file) != contents)
                {
                    throw new UpdateRejectedException("Not the files of the signed feed.");
                }
            }

            return file;
        }
        catch
        {
            file.Dispose();
            throw;
        }
    }

    /// <summary>What <see cref="UpdateManager"/> only gives to a subclass: the feed itself and the package folder.</summary>
    private sealed class FeedManager(IUpdateSource source, IVelopackLocator? locator) : UpdateManager(source, options: null, locator)
    {
        public async Task<bool> IsListedAsync(VelopackAsset asset)
        {
            var feed = await Source.GetReleaseFeed(Log, AppId, Channel, Locator.GetOrCreateStagedUserId(), Locator.GetLatestLocalFullPackage());
            return feed.Assets.Any(a => a.Type == VelopackAssetType.Full && a.Version == asset.Version);
        }

        public string PathOf(VelopackAsset asset) => Path.Combine(Locator.PackagesDir!, Path.GetFileName(asset.FileName));
    }

    private sealed record Package(VelopackAsset Asset, UpdateInfo? Update) : IUpdatePackage
    {
        public string Version => Asset.Version.ToString();
    }
}
