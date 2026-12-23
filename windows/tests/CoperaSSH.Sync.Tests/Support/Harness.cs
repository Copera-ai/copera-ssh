using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>One installed app: its key store and its session, over any client of the API.</summary>
internal abstract class AppDevice(ISyncApi api, string? cacheDirectory = null) : IAsyncDisposable
{
    private AccountSession? _session;

    internal InMemoryKeyStore KeyStore { get; } = new();

    internal AccountSession Session => _session ??= NewSession();

    internal SyncedVaultRepository Repository => Session.Repository ?? throw new InvalidOperationException($"no repository: {Session.State}");

    internal ObjectId UserId => Session.User!.UserId;

    internal ObjectId DeviceId => Session.User!.DeviceId!.Value;

    internal abstract Task SignInAsync();

    internal Task SyncAsync() => Repository.SyncNowAsync();

    internal async Task<Vault> VaultAsync(VaultKind kind = VaultKind.Personal) => (await Repository.GetVaultsAsync()).First(vault => vault.Kind == kind);

    internal async Task<Host?> HostAsync(Host host) => (await Repository.GetSnapshotAsync(host.VaultId)).Find<Host>(host.Id);

    /// <summary>Changes a host as this device sees it now.</summary>
    internal async Task EditAsync(Host host, Func<Host, Host> change) => await Repository.SaveAsync(change((await HostAsync(host))!));

    /// <summary>Quits the app and opens it again.</summary>
    internal async Task RelaunchAsync()
    {
        await Session.DisposeAsync();
        _session = NewSession();
        await _session.RestoreAsync();
    }

    public virtual async ValueTask DisposeAsync()
    {
        await Session.DisposeAsync();
        KeyStore.Dispose();
    }

    private AccountSession NewSession() => new(api, KeyStore, new AccountOptions(cacheDirectory)
    {
        DeviceName = "Fixture PC",
        PollInterval = TimeSpan.FromMilliseconds(10),
        ListenAgainAfter = TimeSpan.FromMilliseconds(10),
    });
}

/// <summary>An app that calls the <see cref="FakeServer"/> directly.</summary>
internal sealed class TestDevice : AppDevice
{
    internal TestDevice(FakeServer server, string? email, string? cacheDirectory = null)
        : this(server, new FakeApi(server, email), cacheDirectory)
    {
    }

    private TestDevice(FakeServer server, FakeApi api, string? cacheDirectory)
        : base(api, cacheDirectory) => (Server, Api) = (server, api);

    internal FakeServer Server { get; }

    internal FakeApi Api { get; }

    internal override Task SignInAsync() => Session.SignInAsync(new NoBrowser());

    private sealed class NoBrowser : IBrowserLauncher
    {
        public Task<bool> OpenAsync(Uri url) => Task.FromResult(false);
    }
}

/// <summary>What every test starts from. Invented people at <c>example.com</c>; keys made during the run.</summary>
internal static class Harness
{
    /// <summary>A P-256 key that is nobody's.</summary>
    internal static string StrangerKey()
    {
        using var key = SoftwareDeviceKey.Generate();
        return Base64Url.Encode(key.PublicKey);
    }

    internal static Dictionary<int, string> Groups(RecoveryKeyConfirmation confirmation) =>
        confirmation.GroupsToConfirm.ToDictionary(index => index, index => confirmation.RecoveryKey.Split('-')[index]);

    /// <summary>A new member on their first device, after the first sync.</summary>
    internal static async Task<(TestDevice Device, string RecoveryKey)> AccountAsync(
        FakeServer server, string email = "alice@example.com", string? cacheDirectory = null)
    {
        var device = new TestDevice(server, email, cacheDirectory);
        return (device, await SetUpAsync(device));
    }

    /// <summary>Signs in and makes the keys. Returns the recovery key.</summary>
    internal static async Task<string> SetUpAsync(AppDevice device)
    {
        await device.SignInAsync();
        var confirmation = await device.Session.BeginSetupAsync();
        await device.Session.CompleteSetupAsync(Groups(confirmation));
        await device.SyncAsync();
        return confirmation.RecoveryKey;
    }

    /// <summary>One member with two devices.</summary>
    internal static async Task<(TestDevice First, TestDevice Second, Vault Vault)> TwoDevicesAsync(string? cacheDirectory = null)
    {
        var server = new FakeServer();
        var (first, recoveryKey) = await AccountAsync(server, cacheDirectory: cacheDirectory);
        var second = new TestDevice(server, "alice@example.com");
        await second.SignInAsync();
        await second.Session.RecoverAsync(recoveryKey);
        await second.SyncAsync();
        return (first, second, await first.VaultAsync());
    }

    internal static Host NewHost(Vault vault, string label = "Original") =>
        new() { VaultId = vault.Id, Address = "app.example.com", Label = label, Username = "root", Port = 22 };

    /// <summary>Polls. A minute by default: only a wait that would never end takes that long, also on a busy PC.</summary>
    internal static async Task UntilAsync(Func<bool> condition, int seconds = 60)
    {
        var deadline = Environment.TickCount64 + (seconds * 1000);
        while (!condition())
        {
            Assert.True(Environment.TickCount64 < deadline, "timed out");
            await Task.Delay(5);
        }
    }

    internal static async Task<ApiErrorCode> CodeOfAsync(Func<Task> call) => (await Assert.ThrowsAsync<ApiException>(call)).Code;

    internal static async Task<SyncError> ErrorOfAsync(Func<Task> call) => (await Assert.ThrowsAsync<SyncException>(call)).Error;
}

/// <summary>A shared vault and its owner; members are added through the owner's app, which grants them.</summary>
internal sealed record SharedVault(FakeServer Server, TestDevice Owner, Vault Vault)
{
    internal ObjectId Id => Vault.Id;

    internal FakeServer.FakeVault State => Server.VaultOf(Id);

    internal static async Task<SharedVault> CreateAsync()
    {
        var server = new FakeServer();
        var (owner, _) = await Harness.AccountAsync(server, "owner@example.com");
        return new SharedVault(server, owner, await owner.Repository.CreateSharedVaultAsync("Team"));
    }

    internal async Task<TestDevice> PersonAsync(string name) => (await Harness.AccountAsync(Server, $"{name}@example.com")).Device;

    internal async Task<TestDevice> AddAsync(string name, ApiRole role = ApiRole.Editor, TestDevice? by = null)
    {
        var device = await PersonAsync(name);
        await (by ?? Owner).Repository.AddAccessAsync(Id, ApiPrincipalType.User, device.UserId, role);
        await device.SyncAsync();
        return device;
    }

    /// <summary>The owner adds someone while no app of theirs is open: a pending member.</summary>
    internal async Task<TestDevice> AddWithoutGrantAsync(string name, ApiRole role = ApiRole.Editor)
    {
        var device = await PersonAsync(name);
        Owner.Api.IsOffline = true;
        using var key = Owner.KeyStore.LoadAccountKey()!.AccountKey;
        lock (Server.Gate)
        {
            Server.PutAccess(Owner.Api.Caller, Id, new ApiPutAccessRequest(ApiPrincipalType.User, device.UserId, role), key.OwnerProofHeader);
        }

        await device.SyncAsync();
        return device;
    }

    internal async Task<Host> SaveAsync(TestDevice device, string label = "Original")
    {
        var host = Harness.NewHost(Vault, label);
        await device.Repository.SaveAsync(host);
        await device.SyncAsync();
        return host;
    }

    internal VaultPhase? PhaseOf(TestDevice device) => device.Repository.GetStatus(Id)?.Phase;

    internal ApiPinKind? PinBy(TestDevice pinner, TestDevice subject) => State.Pins.GetValueOrDefault((pinner.UserId, subject.UserId))?.Kind;

    internal async Task<MemberKeyStatus> KeyStatusAsync(TestDevice subject, TestDevice seenBy) =>
        (await seenBy.Repository.GetMembersAsync(Id)).Single(member => member.Member.UserId == subject.UserId).KeyStatus;

    /// <summary>Under the server's lock.</summary>
    internal void OnServer(Action<FakeServer> change)
    {
        lock (Server.Gate)
        {
            change(Server);
        }
    }
}
