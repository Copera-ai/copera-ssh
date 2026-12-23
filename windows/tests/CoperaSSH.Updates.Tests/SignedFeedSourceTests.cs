using System.IO.Compression;
using System.Net;
using CoperaSSH.Core;
using Velopack;
using Velopack.Locators;
using Velopack.Sources;

namespace CoperaSSH.Updates.Tests;

public sealed class SignedFeedSourceTests : IDisposable
{
    private static readonly (string, string)[] Files = [("lib/app/App.exe", "program"), ("lib/app/index.html", "page")];

    private readonly DirectoryInfo _packages = Directory.CreateTempSubdirectory("copera-ssh-updates-");
    private readonly TestFeed _feed = new();

    public void Dispose() => _packages.Delete(recursive: true);

    [Theory]
    [InlineData("1.0.0", "F1.0.0 F1.0.1 D1.0.1", "1.0.1")]
    [InlineData("1.0.0", "F1.0.0 F1.0.1 D1.0.1 F1.0.2 D1.0.2", "1.0.1 1.0.2")]
    // Skipped a release and the feed only has the newest delta: it would patch the wrong files.
    [InlineData("1.0.0", "F1.0.0 F1.0.2 D1.0.2 F1.0.1", "")]
    [InlineData("1.0.0", "F1.0.2 D1.0.2", "")]
    // The installed version was withdrawn from the feed (a rollback).
    [InlineData("1.0.1", "F1.0.0 F1.0.2 D1.0.2", "")]
    public async Task Offers_deltas_only_along_a_complete_path(string installed, string feed, string deltas)
    {
        var update = await Manager(installed, _feed.Make(feed)).CheckForUpdatesAsync();
        Assert.NotNull(update);
        Assert.Equal(deltas, string.Join(' ', update.DeltasToTarget.Select(d => d.Version.ToString()).Order()));
    }

    [Theory]
    [InlineData("1.0.1", "F1.0.0 F1.0.1 D1.0.1")]
    [InlineData("1.0.2", "F1.0.0 F1.0.1 D1.0.1")] // Never back to a lower version.
    public async Task The_same_version_or_an_older_one_is_up_to_date(string installed, string feed) =>
        Assert.Null(await Manager(installed, _feed.Make(feed)).CheckForUpdatesAsync());

    [Fact]
    public async Task Reads_the_signed_file_and_a_404_reaches_the_service_as_no_feed_yet()
    {
        var downloader = new FakeDownloader(null);
        using var service = Service(Engine(downloader));
        await service.CheckAsync();
        Assert.True(service.Status.NoFeedYet);
        Assert.Equal(UpdateFeed.DefaultUrl + "/updates.win-x64.signed", downloader.LastUrl);
    }

    [Fact]
    public async Task A_package_listed_but_absent_is_an_error()
    {
        using var service = Service(Engine(new FakeDownloader(_feed.Make("F1.0.1"))));
        await service.CheckAsync();
        Assert.Equal((UpdatePhase.Failed, UpdateFailure.PackageMissing), (service.Status.Phase, service.Status.Failure));
    }

    [Fact]
    public async Task A_wrong_signature_downloads_nothing()
    {
        var downloader = new FakeDownloader(new TestFeed().Make("F1.0.1")) { Package = TestFeed.Bytes("1.0.1", "full") };
        using var service = Service(Engine(downloader));
        await service.CheckAsync();
        Assert.Equal((UpdatePhase.Failed, UpdateFailure.FeedNotTrusted), (service.Status.Phase, service.Status.Failure));
        Assert.Equal(0, downloader.Downloads);
        Assert.False(service.ApplyOnExit());
    }

    [Theory]
    [InlineData("other full")] // Another size.
    [InlineData("1.0.1 fulL")] // The same size.
    public async Task A_package_that_is_not_the_signed_one_never_becomes_ready(string contents)
    {
        var downloader = new FakeDownloader(_feed.Make("F1.0.1")) { Package = System.Text.Encoding.UTF8.GetBytes(contents) };
        using var service = Service(Engine(downloader));
        await service.CheckAsync();
        Assert.Equal((UpdatePhase.Failed, UpdateFailure.PackageDamaged), (service.Status.Phase, service.Status.Failure));
        Assert.Equal(1, downloader.Downloads);
    }

    [Fact]
    public async Task The_signed_package_becomes_ready()
    {
        using var service = Service(Engine(new FakeDownloader(_feed.Make("F1.0.1")) { Package = TestFeed.Bytes("1.0.1", "full") }));
        await service.CheckAsync();
        Assert.Equal((UpdatePhase.ReadyToRestart, UpdateFailure.None), (service.Status.Phase, service.Status.Failure));
    }

    [Theory]
    [InlineData("F1.0.0", false)]
    [InlineData("F1.0.0 F1.0.2 D1.0.2", true)]
    public async Task A_downloaded_package_is_deleted_only_when_the_feed_no_longer_lists_it(string feed, bool isKept)
    {
        var (locator, file) = Pending("package"u8.ToArray());
        using var service = Service(Engine(new FakeDownloader(_feed.Make(feed)), locator));
        Assert.Equal((UpdatePhase.ReadyToRestart, "1.0.2"), (service.Status.Phase, service.Status.Version));
        await service.CheckAsync();
        Assert.Equal(isKept ? UpdatePhase.ReadyToRestart : UpdatePhase.UpToDate, service.Status.Phase);
        Assert.Equal(isKept, File.Exists(file));
    }

    [Fact]
    public async Task The_published_package_and_one_rebuilt_with_the_same_files_are_verified()
    {
        var published = TestFeed.Zip(CompressionLevel.Optimal, Files);
        var rebuilt = TestFeed.Zip(CompressionLevel.NoCompression, Files);
        Assert.NotEqual(published, rebuilt);
        var feed = _feed.Make("F1.0.2", full: published, contents: PackageContents.Digest(new MemoryStream(published)));
        foreach (var bytes in new[] { published, rebuilt })
        {
            var engine = Engine(new FakeDownloader(feed), Pending(bytes).Locator);
            Assert.Throws<NoSignedFeedException>(() => engine.Verify(engine.Pending!)); // Nothing to compare with yet.
            Assert.True(await engine.IsListedAsync(engine.Pending!));
            engine.Verify(engine.Pending!);
        }
    }

    [Fact]
    public async Task A_waiting_package_with_another_file_is_deleted_and_never_installed()
    {
        var published = TestFeed.Zip(CompressionLevel.Optimal, Files);
        var feed = _feed.Make("F1.0.2", full: published, contents: PackageContents.Digest(new MemoryStream(published)));
        var (locator, file) = Pending(TestFeed.Zip(CompressionLevel.Optimal, Files[0], ("lib/app/index.html", "evil")));
        using var service = Service(Engine(new FakeDownloader(feed), locator));
        await service.CheckAsync();
        Assert.False(await service.RestartToUpdateAsync());
        Assert.Equal((UpdatePhase.Failed, UpdateFailure.PackageRejected), (service.Status.Phase, service.Status.Failure));
        Assert.False(File.Exists(file));
        Assert.False(service.ApplyOnExit());
    }

    [Fact]
    public async Task A_replayed_feed_does_not_bring_a_withdrawn_version_back()
    {
        var downloader = new FakeDownloader(_feed.Make("F1.0.0", release: 6)) { Package = TestFeed.Bytes("1.0.1", "full") };
        var engine = Engine(downloader);
        Assert.Null(await engine.CheckAsync());
        downloader.Feed = _feed.Make("F1.0.0 F1.0.1", release: 5);
        Assert.Null(await engine.CheckAsync());
    }

    private static UpdateService Service(VelopackEngine engine) =>
        new(engine, () => Task.FromResult(true), () => { }, null, TimeProvider.System);

    private VelopackEngine Engine(FakeDownloader downloader, IVelopackLocator? locator = null)
    {
        var memory = new FeedMemory(null, _feed.PublicKey, TestFeed.Channel, null);
        return new VelopackEngine(new SignedFeedSource(UpdateFeed.DefaultUrl, memory, _feed.PublicKey, downloader), memory, locator ?? Locator("1.0.0"));
    }

    private UpdateManager Manager(string installed, byte[] feed) => new(
        new SignedFeedSource("https://example.invalid/feed", new FeedMemory(null, _feed.PublicKey, TestFeed.Channel, null), _feed.PublicKey, new FakeDownloader(feed)),
        null,
        Locator(installed));

    /// <summary>Version 1.0.2, left by an earlier run of 1.0.0.</summary>
    private (IVelopackLocator Locator, string File) Pending(byte[] bytes)
    {
        var file = Path.Combine(_packages.FullName, "pending-1.0.2-full.nupkg");
        File.WriteAllBytes(file, bytes);
        return (Locator("1.0.0", new VelopackAsset
        {
            PackageId = AppBrand.BundleId,
            Version = SemanticVersion.Parse("1.0.2"),
            Type = VelopackAssetType.Full,
            FileName = Path.GetFileName(file),
        }), file);
    }

    private TestVelopackLocator Locator(string installed, VelopackAsset? local = null) => new(
        AppBrand.BundleId,
        installed,
        _packages.FullName,
        appDir: null,
        rootDir: _packages.FullName,
        updateExe: null,
        channel: TestFeed.Channel,
        logger: null,
        localPackage: local ?? new VelopackAsset { PackageId = AppBrand.BundleId, Version = SemanticVersion.Parse(installed), Type = VelopackAssetType.Full });

    private sealed class FakeDownloader(byte[]? feed) : IFileDownloader
    {
        public byte[]? Feed { get; set; } = feed;

        /// <summary>What every package download gives; null is a 404.</summary>
        public byte[]? Package { get; init; }

        public string LastUrl { get; private set; } = "";

        public int Downloads { get; private set; }

        public Task<byte[]> DownloadBytes(string url, IDictionary<string, string>? headers = null, double timeout = 30)
        {
            LastUrl = url;
            return Feed is null ? throw NotFound() : Task.FromResult(Feed);
        }

        public Task DownloadFile(string url, string targetFile, Action<int> progress, IDictionary<string, string>? headers = null, double timeout = 30, CancellationToken cancelToken = default)
        {
            Downloads++;
            return Package is null ? throw NotFound() : File.WriteAllBytesAsync(targetFile, Package, cancelToken);
        }

        public Task<string> DownloadString(string url, IDictionary<string, string>? headers = null, double timeout = 30) => throw NotFound();

        private static HttpRequestException NotFound() => new("missing", null, HttpStatusCode.NotFound);
    }
}
