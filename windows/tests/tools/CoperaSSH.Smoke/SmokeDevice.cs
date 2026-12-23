using CoperaSSH.Api;
using CoperaSSH.Crypto;
using CoperaSSH.Platform.Windows;
using CoperaSSH.Sync;

namespace CoperaSSH.Smoke;

/// <summary>Where one device keeps its tokens, keys and cache.</summary>
/// <param name="Tokens">OAuth tokens.</param>
/// <param name="Keys">MK and device key.</param>
/// <param name="CacheDirectory"><c>null</c>: in memory.</param>
internal sealed record SmokeStores(ITokenStore Tokens, IKeyStore Keys, string? CacheDirectory)
{
    /// <summary>On Windows what the app uses, DPAPI and the TPM. Elsewhere memory: nothing is written.</summary>
    internal static SmokeStores Open(string folder, Action<string> log)
    {
        if (!OperatingSystem.IsWindows())
        {
            return new SmokeStores(new InMemoryTokenStore(), new InMemoryKeyStore(), null);
        }

        var storage = new WindowsStorage(folder, log);
        return new SmokeStores(storage.Tokens, storage.Keys, storage.AccountCacheDirectory);
    }
}

/// <summary>One installed app without its windows: the real client, session and engine.</summary>
internal sealed class SmokeDevice : IAsyncDisposable
{
    internal SmokeDevice(string name, ApiConfiguration configuration, SmokeStores stores, TimeSpan? pollInterval, Action<string> log)
    {
        Name = name;
        Calls = new CallLog(ApiClient.CreateHandler(), call => log($"      {name}: {call}"));
        Api = new ApiClient(configuration, stores.Tokens, Calls, new EventTiming(), TimeProvider.System);
        var options = new AccountOptions(stores.CacheDirectory, "0.0.0") { DeviceName = $"Smoke test, {name}" };
        Session = new AccountSession(Api, stores.Keys, pollInterval is { } interval ? options with { PollInterval = interval } : options);
    }

    internal string Name { get; }

    internal CallLog Calls { get; }

    internal ApiClient Api { get; }

    internal AccountSession Session { get; }

    internal SyncedVaultRepository Repository => Session.Repository ?? throw new SmokeException($"{Name} is not unlocked: {Session.State}");

    public async ValueTask DisposeAsync()
    {
        await Session.DisposeAsync();
        Api.Dispose();
    }
}

/// <summary>What was expected did not happen. The message is printed: no names, ids or secrets.</summary>
internal sealed class SmokeException(string message) : Exception(message);
