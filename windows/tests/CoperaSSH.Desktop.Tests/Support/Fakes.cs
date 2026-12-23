using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Sftp;

namespace CoperaSSH.Desktop.Tests;

/// <summary>Answers questions as the test says and remembers them.</summary>
internal sealed class FakeDialogs : IDialogs
{
    internal List<ConfirmRequest> Asked { get; } = [];

    internal DialogChoice Answer { get; set; } = DialogChoice.Primary;

    /// <summary>What happens while a question is open.</summary>
    internal Func<Task>? WhileAsking { get; set; }

    internal string? Text { get; set; }

    internal PermissionMode? Permissions { get; set; }

    internal ConflictDecision Conflict { get; set; } = new(ConflictResolution.Cancel);

    internal List<ConflictQuestion> Conflicts { get; } = [];

    public Task<PermissionMode?> AskPermissionsAsync(string name, PermissionMode mode) => Task.FromResult(Permissions);

    public Task<ConflictDecision> AskConflictAsync(ConflictQuestion question, CancellationToken cancellationToken)
    {
        Conflicts.Add(question);
        return Task.FromResult(Conflict);
    }

    internal Sync.RecoveryKeyChange? ShownKey { get; private set; }

    public Task ShowRecoveryKeyAsync(AccountModel account, Sync.RecoveryKeyChange change)
    {
        ShownKey = change;
        return Task.CompletedTask;
    }

    public async Task<DialogChoice> AskAsync(ConfirmRequest request)
    {
        Asked.Add(request);
        await (WhileAsking?.Invoke() ?? Task.CompletedTask);
        return Answer;
    }

    public Task<string?> AskTextAsync(string title, string label, string text, string action) => Task.FromResult(Text);
}

internal sealed class FakeShell : IShell
{
    internal string? Copied { get; private set; }

    internal string? Path { get; set; }

    internal string? Opened { get; private set; }

    internal bool IsFullScreen { get; private set; }

    public bool OpenFile(string path)
    {
        Opened = path;
        return true;
    }

    public void CopyText(string text) => Copied = text;

    internal string? CopiedSecret { get; private set; }

    public void CopySecret(string text) => CopiedSecret = text;

    public void ToggleFullScreen() => IsFullScreen = !IsFullScreen;

    public Task<string?> PickFileAsync(string action) => Task.FromResult(Path);

    public Task<string?> PickSaveFileAsync(string suggestedName, string kind, string extension) => Task.FromResult(Path);
}

/// <summary>A main model over vaults in memory.</summary>
internal sealed class Bench : IAsyncDisposable
{
    private readonly TemporaryFolder _local = new();
    private readonly TemporaryFolder _server = new();

    private Bench(string knownHosts)
    {
        (LocalFiles, ServerFiles) = (new FolderFiles(_local.Path, isRemote: false), new FolderFiles(_server.Path, isRemote: true));
        Main = new MainModel(new MainServices(new AccountServices(new LocalVaultStore(() => Vaults, () => { })), Settings, Dialogs, Shell, knownHosts, UseTransport)
        {
            LocalFiles = LocalFiles,
            OpenFiles = _ => ServerFiles,
        });

        FakeTransport UseTransport(Ssh.IKnownHostsStore store)
        {
            Transport.KnownHosts = store;
            return Transport;
        }
    }

    internal FolderFiles LocalFiles { get; }

    internal FolderFiles ServerFiles { get; }

    internal string LocalFolder => _local.Path;

    internal string ServerFolder => _server.Path;

    internal FakeTransport Transport { get; } = new();

    internal MemoryLocalVaults Vaults { get; } = MemoryLocalVaults.WithPersonal();

    internal SettingsStore Settings { get; } = new(null);

    internal FakeDialogs Dialogs { get; } = new();

    internal FakeShell Shell { get; } = new();

    internal MainModel Main { get; }

    internal VaultSnapshot Snapshot => Main.Snapshot;

    public async ValueTask DisposeAsync()
    {
        await Main.DisposeAsync();
        _local.Dispose();
        _server.Dispose();
    }

    /// <summary>Runs a test on a UI thread with a started model.</summary>
    internal static void Run(Func<Bench, Task> test, bool demo = false, string knownHosts = "/nowhere/known_hosts") => UiThread.Run(async () =>
    {
        await using var bench = new Bench(knownHosts);
        if (demo)
        {
            await DemoData.PopulateAsync(bench.Vaults);
        }

        await bench.Main.StartAsync();
        bench.Main.Store.SaveDelay = TimeSpan.Zero;
        await test(bench);
    });

    internal async Task<T> AddAsync<T>(T item)
        where T : VaultItem
    {
        await Main.Store.SaveAsync(item);
        return item;
    }

    internal Host HostNamed(string name) => Snapshot.Hosts.Single(host => host.DisplayName == name);

    internal HostGroup GroupNamed(string name) => Snapshot.Groups.Single(group => group.Name == name);

    internal ObjectId Vault => Main.Store.CurrentVaultId;
}

internal sealed class TemporaryFolder : IDisposable
{
    internal string Path { get; } = Directory.CreateTempSubdirectory("copera-ssh-tests-").FullName;

    public void Dispose() => Directory.Delete(Path, recursive: true);

    internal string File(string name, string? content = null)
    {
        var path = System.IO.Path.Combine(Path, name);
        if (content is not null)
        {
            System.IO.File.WriteAllText(path, content);
        }

        return path;
    }
}
