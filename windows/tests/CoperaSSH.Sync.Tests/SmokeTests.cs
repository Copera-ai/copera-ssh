using System.Collections.Concurrent;
using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Smoke;

namespace CoperaSSH.Sync.Tests;

/// <summary>The smoke program of tests/tools, against the HTTP server of these tests.</summary>
public sealed class SmokeTests : IDisposable
{
    private const string Email = "alice@example.com";

    private readonly TempDirectory _directory = new();
    private readonly FakeTerminal _terminal = new();

    public void Dispose() => _directory.Dispose();

    [Fact]
    public void A_new_member_goes_through_every_step_and_only_the_account_is_left() => UiThread.Run(async () =>
    {
        await using var copera = await HttpCopera.StartAsync();

        Assert.True(await RunAsync(copera), _terminal.Text);

        Assert.DoesNotContain("FAIL", _terminal.Text, StringComparison.Ordinal);
        Assert.Contains("PASS  first setup", _terminal.Text, StringComparison.Ordinal);
        Assert.Contains("PASS  pair the second device", _terminal.Text, StringComparison.Ordinal);
        Assert.Contains("PASS  rotate the keys", _terminal.Text, StringComparison.Ordinal);
        await ExpectOnlyTheAccountAsync(copera);
    });

    [Fact]
    public void A_member_with_keys_opens_them_with_the_recovery_key_and_keeps_their_vaults() => UiThread.Run(async () =>
    {
        await using var copera = await HttpCopera.StartAsync();
        await using var app = new HttpDevice(copera, Email);
        _terminal.RecoveryKey = await Harness.SetUpAsync(app);
        var own = await app.Repository.CreateSharedVaultAsync("Team");
        var host = Harness.NewHost(own);
        await app.Repository.SaveAsync(host);
        await app.SyncAsync();
        _terminal.Mistakes = 1;

        Assert.True(await RunAsync(copera), _terminal.Text);

        Assert.Contains("PASS  open the account with the recovery key", _terminal.Text, StringComparison.Ordinal);
        await app.SyncAsync();
        Assert.Equal(["Personal", "Team"], (await app.Repository.GetVaultsAsync()).Select(vault => vault.Name).Order());
        Assert.Equal(host.Label, (await app.HostAsync(host))!.Label);
        Assert.Single(await app.Session.GetDevicesAsync());
    });

    [Fact]
    public void Another_device_that_asks_at_the_same_time_is_not_approved() => UiThread.Run(async () =>
    {
        await using var copera = await HttpCopera.StartAsync();
        await using var app = new HttpDevice(copera, Email);
        _terminal.RecoveryKey = await Harness.SetUpAsync(app);
        await using var other = new HttpDevice(copera, Email);
        await other.SignInAsync();
        using var asking = other.Session.CreatePairingRequest();
        _ = asking.StartAsync();

        Assert.True(await RunAsync(copera), _terminal.Text);

        Assert.IsType<PairingState.Waiting>(asking.State);
        Assert.Equal(AccountState.NeedsDeviceApproval, other.Session.State);
    });

    [Fact]
    public void A_refused_optional_step_is_told_and_the_others_go_on() => UiThread.Run(async () =>
    {
        await using var copera = await HttpCopera.StartAsync();
        copera.OnRequest = route => route == "DELETE /vaults/:id/items/:itemId"
            && _terminal.Text.Contains("PASS  delete a host", StringComparison.Ordinal)
            ? new ApiException(400, ApiErrorCode.ValidationError, "secret text of the server")
            : null;

        Assert.False(await RunAsync(copera));

        Assert.Contains("FAIL  delete an item that never existed (baseRev 0): 400 ValidationError", _terminal.Text, StringComparison.Ordinal);
        Assert.Contains("DELETE /public/v1/ssh/vaults/:id/items/:id: 400 VALIDATION_ERROR", _terminal.Text, StringComparison.Ordinal);
        Assert.Contains("PASS  edit under the new key", _terminal.Text, StringComparison.Ordinal);
        Assert.Contains("1 failed.", _terminal.Text, StringComparison.Ordinal);
        Assert.DoesNotContain("secret text", _terminal.Text, StringComparison.Ordinal);
        await ExpectOnlyTheAccountAsync(copera);
    });

    [Fact]
    public void A_run_that_stops_half_way_still_deletes_what_it_made() => UiThread.Run(async () =>
    {
        await using var copera = await HttpCopera.StartAsync();
        using var stop = new CancellationTokenSource();
        _terminal.OnLine = line =>
        {
            if (line.StartsWith("PASS  the second device is registered", StringComparison.Ordinal))
            {
                stop.Cancel();
            }
        };

        Assert.False(await RunAsync(copera, cancellationToken: stop.Token));

        Assert.DoesNotContain("PASS  pair", _terminal.Text, StringComparison.Ordinal);
        await ExpectOnlyTheAccountAsync(copera);
    });

    [Fact]
    public void What_an_interrupted_run_left_is_deleted_by_the_next_one() => UiThread.Run(async () =>
    {
        await using var copera = await HttpCopera.StartAsync();
        copera.OnRequest = route => route == "DELETE /vaults/:id" ? new ApiException(403, ApiErrorCode.InvalidKeyProof) : null;
        Assert.False(await RunAsync(copera));
        Assert.Contains("Not deleted: Smoke test ", _terminal.Text, StringComparison.Ordinal);
        Assert.Contains(copera.Server.Vaults, vault => vault.Kind == ApiVaultKind.Shared);
        copera.OnRequest = null;

        Assert.True(await RunAsync(copera), _terminal.Text);

        Assert.Contains("PASS  delete what an earlier run left", _terminal.Text, StringComparison.Ordinal);
        await ExpectOnlyTheAccountAsync(copera);
    });

    /// <summary>On Windows with DPAPI and, on a PC that has one, the TPM. Elsewhere in memory.</summary>
    [Fact]
    public void The_stores_it_uses_by_itself_work_and_are_left_empty() => UiThread.Run(async () =>
    {
        await using var copera = await HttpCopera.StartAsync();

        Assert.True(await RunAsync(copera, open: name => SmokeStores.Open(Path.Combine(_directory.Path, name), _terminal.Line)), _terminal.Text);

        var deviceKeys = _terminal.Text.Split('\n').Count(line => line.StartsWith("device key: ", StringComparison.Ordinal));
        Assert.True(OperatingSystem.IsWindows() ? deviceKeys >= 2 : deviceKeys == 0, _terminal.Text);
        await ExpectOnlyTheAccountAsync(copera);
    });

    [Theory]
    [InlineData("dev", "https://api-dev.copera.ai")]
    [InlineData("production", "https://api.copera.ai")]
    [InlineData("https://api.copera.ai", "https://api.copera.ai")]
    [InlineData("http://127.0.0.1:3000", "http://127.0.0.1:3000")]
    [InlineData("http://localhost:3000", "http://localhost:3000")]
    public void The_origin_is_a_Copera_or_this_computer(string text, string origin) =>
        Assert.Equal(origin, SmokeOptions.Parse(["--origin", text, "--data", "smoke"]).Configuration.Origin);

    [Theory]
    [InlineData("https://example.com")]
    [InlineData("https://api.copera.ai.example.com")]
    [InlineData("https://api.copera.ai:8443")]
    [InlineData("https://localhost")]
    [InlineData("http://api.copera.ai")]
    [InlineData("http://127.0.0.1.example.com")]
    [InlineData("")]
    public void Any_other_origin_is_refused(string text) =>
        Assert.Throws<FormatException>(() => SmokeOptions.Parse(["--origin", text, "--data", "smoke"]));

    [Fact]
    public void A_folder_with_files_of_something_else_is_refused()
    {
        File.WriteAllText(Path.Combine(_directory.Path, "vaults.db"), "");

        Assert.Throws<FormatException>(() => new SmokeFolder(_directory.Path));
        Assert.Single(Directory.EnumerateFileSystemEntries(_directory.Path));
    }

    private async Task<bool> RunAsync(
        HttpCopera copera, Func<string, SmokeStores>? open = null, CancellationToken cancellationToken = default)
    {
        var configuration = new ApiConfiguration(copera.Origin);
        var folder = new SmokeFolder(Path.Combine(_directory.Path, "smoke"));
        List<SmokeStores> stores = [];
        var run = new SmokeRun(
            configuration, folder,
            name =>
            {
                stores.Add(open?.Invoke(name) ?? new SmokeStores(new RecordingTokenStore(_terminal.Secrets), new InMemoryKeyStore(), null));
                return stores[^1];
            },
            new HttpDevice.Browser(Email), _terminal)
        { PollInterval = TimeSpan.FromMilliseconds(10) };

        var passed = await run.RunAsync(cancellationToken);

        Assert.All(stores, store =>
        {
            Assert.Null(store.Tokens.Load());
            Assert.Null(store.Keys.LoadAccountKey());
            Assert.Null(store.Keys.LoadDeviceKey());
        });
        foreach (var secret in _terminal.Secrets.Concat([Email, .. copera.Server.Vaults.Select(vault => vault.Id.ToString())]))
        {
            Assert.DoesNotContain(secret, _terminal.Text, StringComparison.OrdinalIgnoreCase);
        }

        return passed;
    }

    /// <summary>The keys and the personal vault stay; the vault and the two devices of the run do not.</summary>
    private async Task ExpectOnlyTheAccountAsync(HttpCopera copera)
    {
        await using var app = new HttpDevice(copera, Email);
        await app.SignInAsync();
        await app.Session.RecoverAsync(_terminal.RecoveryKey!);
        await app.SyncAsync();
        Assert.Equal(VaultKind.Personal, Assert.Single(await app.Repository.GetVaultsAsync()).Kind);
        Assert.Single(await app.Session.GetDevicesAsync());
    }

    /// <summary>A person who keeps the recovery key and types it when asked, wrong the first <see cref="Mistakes"/> times.</summary>
    private sealed class FakeTerminal : ISmokeTerminal
    {
        private readonly ConcurrentQueue<string> _lines = [];
        private string? _recoveryKey;

        internal string Text => string.Join('\n', _lines);

        internal ConcurrentBag<string> Secrets { get; } = [];

        internal Action<string>? OnLine { get; set; }

        internal int Mistakes { get; set; }

        internal string? RecoveryKey
        {
            get => _recoveryKey;
            set
            {
                _recoveryKey = value;
                Secrets.Add(value!);
            }
        }

        public void Line(string text)
        {
            _lines.Enqueue(text);
            OnLine?.Invoke(text);
        }

        public string AskSecret(string question) => Mistakes-- > 0 ? "WRONG" : RecoveryKey!;

        public IReadOnlyDictionary<int, string> ConfirmRecoveryKey(string recoveryKey, IReadOnlyList<int> groups)
        {
            RecoveryKey = recoveryKey;
            return groups.ToDictionary(index => index, index => recoveryKey.Split('-')[index]);
        }
    }

    private sealed class RecordingTokenStore(ConcurrentBag<string> secrets) : ITokenStore
    {
        private readonly InMemoryTokenStore _tokens = new();

        public AuthTokens? Load() => _tokens.Load();

        public void Save(AuthTokens tokens)
        {
            secrets.Add(tokens.AccessToken);
            secrets.Add(tokens.RefreshToken);
            _tokens.Save(tokens);
        }

        public void Clear() => _tokens.Clear();
    }
}
