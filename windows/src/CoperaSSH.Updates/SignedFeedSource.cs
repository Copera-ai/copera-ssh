using System.Security.Cryptography;
using Velopack;
using Velopack.Exceptions;
using Velopack.Logging;
using Velopack.Sources;

namespace CoperaSSH.Updates;

/// <summary>
/// Gives Velopack only what the signed feed says, and checks each downloaded package, full or delta, before Velopack opens it.
/// <para>
/// Velopack applies whatever deltas are newer than the local package without checking that the first one was built from it,
/// so a client that skipped a release can report the new version and keep old files. Deltas are offered only when the feed
/// still lists the full package of the version this client would patch and every later version has a delta.
/// </para>
/// </summary>
internal sealed class SignedFeedSource(string baseUrl, FeedMemory memory, string publicKey, IFileDownloader? downloader = null)
    : SimpleWebSource(baseUrl, downloader)
{
    public override async Task<VelopackAssetFeed> GetReleaseFeed(
        IVelopackLogger logger,
        string? appId,
        string channel,
        Guid? stagingId = null,
        VelopackAsset? latestLocalRelease = null)
    {
        var file = await Downloader.DownloadBytes($"{BaseUri.ToString().TrimEnd('/')}/{SignedFeed.FileName(channel)}", null, Timeout).ConfigureAwait(false);
        var assets = memory.Remember(SignedFeed.Read(file, publicKey, channel)).Assets;
        var from = latestLocalRelease?.Version;
        var fulls = assets.Where(a => a.Type == VelopackAssetType.Full).Select(a => a.Version).ToHashSet();
        var deltas = assets.Where(a => a.Type == VelopackAssetType.Delta).Select(a => a.Version).ToHashSet();
        if (from is not null && fulls.Contains(from) && fulls.Where(v => v > from).All(deltas.Contains))
        {
            return new VelopackAssetFeed { Assets = [.. assets] };
        }

        logger.Log(VelopackLogLevel.Information, $"No safe delta path from {from}: full package only.", null);
        return new VelopackAssetFeed { Assets = [.. assets.Where(a => a.Type == VelopackAssetType.Full)] };
    }

    public override async Task DownloadReleaseEntry(
        IVelopackLogger logger,
        VelopackAsset releaseEntry,
        string localFile,
        Action<int> progress,
        CancellationToken cancelToken = default)
    {
        await base.DownloadReleaseEntry(logger, releaseEntry, localFile, progress, cancelToken).ConfigureAwait(false);
        await using var package = File.OpenRead(localFile);
        if (package.Length != releaseEntry.Size
            || !IsHash(await SHA256.HashDataAsync(package, cancelToken).ConfigureAwait(false), releaseEntry.SHA256))
        {
            throw new ChecksumFailedException(localFile, "Not the package of the signed feed.");
        }
    }

    internal static bool IsHash(byte[] hash, string expected) =>
        Convert.ToHexString(hash).Equals(expected, StringComparison.OrdinalIgnoreCase);
}
