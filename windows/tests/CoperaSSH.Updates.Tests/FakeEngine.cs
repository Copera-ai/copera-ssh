namespace CoperaSSH.Updates.Tests;

internal sealed record FakePackage(string Version) : IUpdatePackage;

internal sealed class FakeEngine : IUpdateEngine
{
    public bool IsInstalled { get; init; } = true;

    public string? CurrentVersion => IsInstalled ? "1.0.0" : null;

    public IUpdatePackage? Pending { get; init; }

    public Func<Task<IUpdatePackage?>> Check { get; set; } = () => Task.FromResult<IUpdatePackage?>(null);

    public Func<Action<int>, Task> Download { get; set; } = _ => Task.CompletedTask;

    public Action Install { get; set; } = () => { };

    public Action Verification { get; set; } = () => { };

    /// <summary>By default the feed lists what <see cref="Check"/> answers.</summary>
    public Func<IUpdatePackage, Task<bool>>? Listed { get; set; }

    public List<string> Discarded { get; } = [];

    public int Checks { get; private set; }

    public List<(string Version, bool Restart)> Installs { get; } = [];

    public Task<IUpdatePackage?> CheckAsync()
    {
        Checks++;
        return Check();
    }

    public async Task<bool> IsListedAsync(IUpdatePackage package) =>
        Listed is { } listed ? await listed(package) : (await Check())?.Version == package.Version;

    public void Discard(IUpdatePackage package) => Discarded.Add(package.Version);

    public Task DownloadAsync(IUpdatePackage package, Action<int> progress) => Download(progress);

    public void Verify(IUpdatePackage package) => Verification();

    public void InstallAfterExit(IUpdatePackage package, bool restart)
    {
        Install();
        Installs.Add((package.Version, restart));
    }
}
