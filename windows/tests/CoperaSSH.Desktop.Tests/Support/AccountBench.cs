using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Sync;
using CoperaSSH.Sync.Tests;

namespace CoperaSSH.Desktop.Tests;

/// <summary>An app on one PC, with an account on a server in memory. Invented people at <c>example.com</c>.</summary>
internal sealed class AccountBench : IAsyncDisposable, IBrowserLauncher
{
    private readonly InMemoryKeyStore _keys = new();
    private readonly string? _folder;

    internal AccountBench(FakeServer server, string email = "alice@example.com", string? folder = null, MemoryLocalVaults? local = null)
    {
        _folder = folder;
        Local = local ?? MemoryLocalVaults.WithPersonal();
        Api = new FakeApi(server, email);
        Settings = new SettingsStore(folder is null ? null : Path.Combine(folder, "settings.json"));
        Main = NewMain();
    }

    internal FakeApi Api { get; }

    internal MemoryLocalVaults Local { get; }

    internal LocalVaultException? LocalProblem { get; set; }

    internal SettingsStore Settings { get; }

    internal FakeDialogs Dialogs { get; } = new();

    internal MainModel Main { get; private set; }

    /// <summary>Of the account made last.</summary>
    internal string RecoveryKey { get; private set; } = "";

    internal AccountModel Account => Main.Account;

    internal AccountScreen Screen => Account.Screen;

    public Task<bool> OpenAsync(Uri url) => Task.FromResult(true);

    public async ValueTask DisposeAsync()
    {
        await Main.DisposeAsync();
        _keys.Dispose();
    }

    internal async Task RelaunchAsync()
    {
        await Main.DisposeAsync();
        Main = NewMain();
        await Main.StartAsync();
    }

    /// <summary>Signs in and makes the keys of a new account. Returns the recovery key.</summary>
    internal async Task<string> SetUpAsync()
    {
        await Account.SignInAsync();
        await Account.CreateRecoveryKeyAsync();
        var shown = Account.Recovery!;
        await Account.FinishSetupAsync(shown.GroupsToConfirm.ToDictionary(index => index, index => shown.RecoveryKey.Split('-')[index]));
        await UntilAsync(() => Screen == AccountScreen.None);
        return RecoveryKey = shown.RecoveryKey;
    }

    internal static Task UntilAsync(Func<bool> condition) => UiThread.Until(condition);

    private MainModel NewMain()
    {
        var session = new AccountSession(Api, _keys, new AccountOptions(_folder is null ? null : Path.Combine(_folder, "account")) { DeviceName = "Fixture PC" });
        var local = new LocalVaultStore(() => LocalProblem is null ? Local : throw LocalProblem, () => LocalProblem = null);
        var account = new AccountServices(local, session, this)
        {
            MoveJournalPath = _folder is null ? null : Path.Combine(_folder, "move.json"),
        };
        return new MainModel(new MainServices(account, Settings, Dialogs, new FakeShell(), "/nowhere/known_hosts", _ => new FakeTransport()));
    }
}
