using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;
using Microsoft.Data.Sqlite;

namespace CoperaSSH.Sync.Tests;

/// <summary>What one failure must not stop, and what it must not lose.</summary>
public class ResilienceTests
{
    [Fact]
    public async Task A_page_that_could_not_be_stored_is_pulled_again()
    {
        using var directory = new TempDirectory();
        var (first, second, vault) = await Harness.TwoDevicesAsync(directory.Path);
        await using var a = first;
        await using var b = second;
        first.Api.IsDeaf = true;
        await first.SyncAsync();
        RunSql(directory, """
            CREATE TRIGGER full BEFORE INSERT ON vaults WHEN NEW.cursor > (SELECT cursor FROM vaults WHERE id = NEW.id)
            BEGIN SELECT RAISE(ABORT, 'disk full'); END
            """);
        var host = Harness.NewHost(vault);
        await second.Repository.SaveAsync(host);
        await second.SyncAsync();
        await first.SyncAsync();
        Assert.Null(await first.HostAsync(host));
        Assert.Equal(VaultPhaseKind.Error, first.Repository.GetStatus(vault.Id)!.Phase.Kind);
        RunSql(directory, "DROP TRIGGER full");
        await first.SyncAsync();
        Assert.NotNull(await first.HostAsync(host));
    }

    [Fact]
    public void The_highest_key_version_and_the_pins_outlive_the_vault()
    {
        using var cache = new SyncCache();
        var (vault, granter) = (ObjectId.NewId(), ObjectId.NewId());
        cache.SaveGrant(new GrantRecord(new ApiVaultGrant(vault, 3, granter, "", ""), null), vault);
        cache.SavePin(vault, granter, new PinRecord(PinKind.Verified, [1]));
        cache.DeleteVault(vault);
        Assert.Equal(3, cache.GetHighestKeyVersion(vault));
        Assert.Equal(PinKind.Verified, cache.GetPin(vault, granter)!.Kind);
        cache.Wipe();
        Assert.Equal(0, cache.GetHighestKeyVersion(vault));
        Assert.Null(cache.GetPin(vault, granter));
    }

    [Fact]
    public async Task An_older_cache_with_nothing_unsent_is_made_again_from_the_server()
    {
        using var directory = new TempDirectory();
        var (first, second, vault) = await Harness.TwoDevicesAsync(directory.Path);
        await using var a = first;
        await using var b = second;
        var host = Harness.NewHost(vault);
        await first.Repository.SaveAsync(host);
        await first.SyncAsync();
        await first.Session.DisposeAsync();
        WriteOlderCache(directory);
        await first.RelaunchAsync();
        await first.SyncAsync();
        Assert.Equal(AccountState.Ready, first.Session.State);
        Assert.NotNull(await first.HostAsync(host));
        Assert.Equal(2, (await first.Session.GetDevicesAsync()).Count);
    }

    [Fact]
    public async Task An_older_cache_with_unsent_changes_is_left_alone_and_told()
    {
        using var directory = new TempDirectory();
        var (device, _) = await Harness.AccountAsync(new FakeServer(), cacheDirectory: directory.Path);
        await using var a = device;
        await device.Session.DisposeAsync();
        WriteOlderCache(directory, "INSERT INTO outbox VALUES (x'01'), (x'02'); CREATE TABLE kept (blob BLOB); INSERT INTO kept VALUES (x'03')");
        var file = Path.Combine(directory.Path, SyncCache.SyncFileName);
        var before = File.ReadAllBytes(file);

        var failure = await Assert.ThrowsAsync<SyncException>(device.RelaunchAsync);
        Assert.Equal((SyncError.CacheOutdated, 3), (failure.Error, failure.Count));
        Assert.Equal(3, await device.Session.CountUnsyncedChangesAsync());
        failure = await Assert.ThrowsAsync<SyncException>(() => device.Session.SignOutAsync());
        Assert.Equal((SyncError.UnsyncedChanges, 3), (failure.Error, failure.Count));
        Assert.Equal(before, File.ReadAllBytes(file));

        await device.Session.SignOutAsync(force: true);
        Assert.Empty(Directory.GetFiles(directory.Path));
    }

    [Theory]
    [InlineData(SyncCache.SyncFileName, 99)] // Of a newer version of the app.
    [InlineData(SyncCache.LocalFileName, 1)] // The server has no copy of these vaults.
    public void Any_other_cache_of_another_version_is_left_alone(string fileName, int version)
    {
        using var directory = new TempDirectory();
        WriteOlderCache(directory, fileName: fileName, version: version);
        var before = File.ReadAllBytes(Path.Combine(directory.Path, fileName));
        Assert.Equal(SyncError.CacheUnreadable, Assert.Throws<SyncException>(() => new SyncCache(directory.Path, fileName)).Error);
        Assert.Equal(before, File.ReadAllBytes(Path.Combine(directory.Path, fileName)));
    }

    [Fact]
    public async Task Signing_out_works_after_the_event_stream_failed()
    {
        using var directory = new TempDirectory();
        var (device, _) = await Harness.AccountAsync(new FakeServer(), cacheDirectory: directory.Path);
        await using var a = device;
        device.Api.EventsFailure = new InvalidOperationException("the token file is in use");
        await device.RelaunchAsync();
        await device.SyncAsync();
        await device.Session.SignOutAsync(force: true);
        Assert.Equal(AccountState.SignedOut, device.Session.State);
        Assert.Null(device.KeyStore.LoadAccountKey());
        Assert.Empty(Directory.GetFiles(directory.Path));
    }

    [Fact]
    public async Task Events_arrive_again_after_the_stream_failed()
    {
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        second.Api.EventsFailure = new InvalidOperationException("the token file is in use");
        await second.RelaunchAsync();
        await second.SyncAsync();
        second.Api.EventsFailure = null;
        var host = Harness.NewHost(vault);
        await first.Repository.SaveAsync(host);
        await Harness.UntilAsync(() => second.HostAsync(host).GetAwaiter().GetResult() is not null);
    }

    /// <summary>Well before the timer, which comes every half a minute.</summary>
    [Fact]
    public async Task A_sync_asked_for_that_failed_is_tried_again()
    {
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        second.Api.IsDeaf = true;
        await second.RelaunchAsync();
        await second.SyncAsync();
        var host = Harness.NewHost(vault);
        await first.Repository.SaveAsync(host);
        await first.SyncAsync();
        second.Api.IsOffline = true;
        await second.SyncAsync();
        Assert.Null(await second.HostAsync(host));
        second.Api.IsOffline = false;
        await Harness.UntilAsync(() => second.HostAsync(host).GetAwaiter().GetResult() is not null, seconds: 20);
    }

    [Fact]
    public async Task An_edit_made_while_the_one_before_it_is_sealed_again_is_kept()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await using var member = await shared.AddAsync("member");
        member.Api.IsDeaf = true;
        await member.SyncAsync();
        member.Api.IsOffline = true;
        var host = Harness.NewHost(shared.Vault, "One");
        await member.Repository.SaveAsync(host);
        await owner.Repository.RotateKeysAsync(shared.Id);
        var repository = member.Repository;
        await repository.ExclusiveAsync(async cancellationToken =>
        {
            member.Api.IsOffline = false;
            await repository.RefreshVaultAsync(repository.NextPending(0)!.Value.Vault!, cancellationToken);
            var (entry, vault) = repository.NextPending(0)!.Value;
            await member.EditAsync(host, item => item with { Label = "Two" });
            await repository.PushAsync(entry, vault!, cancellationToken);
        });
        await member.SyncAsync();
        await owner.SyncAsync();
        Assert.Equal("Two", (await owner.HostAsync(host))!.Label);
    }

    [Fact]
    public async Task A_vault_that_cannot_rotate_does_not_stop_the_others()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await using var member = await shared.AddAsync("member");
        var other = await owner.Repository.CreateSharedVaultAsync("Other");
        await owner.Repository.AddAccessAsync(other.Id, ApiPrincipalType.User, member.UserId, ApiRole.Editor);
        shared.OnServer(server =>
        {
            server.RotationFailures[shared.Id] = FakeServer.Fail(400, ApiErrorCode.ValidationError);
            server.RotationFailures[other.Id] = FakeServer.Fail(500, ApiErrorCode.Unknown);
            server.VaultOf(shared.Id).RotationPending = true;
            server.VaultOf(other.Id).RotationPending = true;
        });
        await owner.SyncAsync();
        Assert.Equal((VaultPhaseKind.Error, VaultPhaseKind.Error), (shared.PhaseOf(owner)!.Kind, owner.Repository.GetStatus(other.Id)!.Phase.Kind));
        var personal = await owner.VaultAsync();
        Assert.Equal(VaultPhase.Synced, owner.Repository.GetStatus(personal.Id)!.Phase);
        shared.OnServer(server => server.RotationFailures.Clear());
        await owner.SyncAsync();
        Assert.Equal((2, 2), (shared.State.KeyVersion, shared.Server.VaultOf(other.Id).KeyVersion));
        Assert.Equal((VaultPhase.Synced, VaultPhase.Synced), (shared.PhaseOf(owner), owner.Repository.GetStatus(other.Id)!.Phase));
    }

    [Fact]
    public async Task A_vault_does_not_stay_rotating_when_another_manager_finishes()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await using var manager = await shared.AddAsync("manager", ApiRole.Manager);
        owner.Api.IsDeaf = true;
        await owner.SyncAsync();
        shared.OnServer(server => server.RotationFailures[shared.Id] =
            new ApiException(429, ApiErrorCode.RateLimited) { RetryAfter = TimeSpan.FromSeconds(1) });
        await Assert.ThrowsAsync<ApiException>(() => owner.Repository.RotateKeysAsync(shared.Id));
        Assert.NotEqual(VaultPhaseKind.Rotating, shared.PhaseOf(owner)!.Kind);
        shared.OnServer(server => server.RotationFailures.Clear());
        await manager.Repository.RotateKeysAsync(shared.Id);
        await owner.SyncAsync();
        Assert.Equal(VaultPhase.Synced, shared.PhaseOf(owner));
    }

    [Fact]
    public async Task A_device_key_that_cannot_be_used_any_more_is_replaced_by_the_recovery_key()
    {
        var server = new FakeServer();
        var (first, recoveryKey) = await Harness.AccountAsync(server);
        await using var a = first;
        using var keys = new InMemoryKeyStore();
        var api = new FakeApi(server, "alice@example.com");
        await using var session = new AccountSession(api, new ClearedKeyStore(keys), new AccountOptions(null));
        lock (server.Gate)
        {
            api.AdoptTokens(server.IssueGrant("alice@example.com").AccessToken, "");
        }

        await session.RestoreAsync();
        Assert.Equal(AccountState.NeedsDeviceApproval, session.State);
        await session.RecoverAsync(recoveryKey);
        Assert.Equal(AccountState.Ready, session.State);
        Assert.NotNull(keys.LoadDeviceKey());
    }

    /// <summary>Tables no released version has.</summary>
    private static void WriteOlderCache(
        TempDirectory directory, string sql = "", string fileName = SyncCache.SyncFileName, int version = 1)
    {
        File.Delete(Path.Combine(directory.Path, fileName));
        RunSql(
            directory, $"CREATE TABLE meta (old TEXT); CREATE TABLE outbox (blob BLOB); PRAGMA user_version = {version}; {sql}", fileName);
    }

    private static void RunSql(TempDirectory directory, string sql, string fileName = SyncCache.SyncFileName)
    {
        using var connection = new SqliteConnection($"Data Source={Path.Combine(directory.Path, fileName)};Pooling=False");
        connection.Open();
        using var command = connection.CreateCommand();
        command.CommandText = sql;
        command.ExecuteNonQuery();
    }

    /// <summary>Its stored device key is gone from the hardware until a new one is saved.</summary>
    private sealed class ClearedKeyStore(InMemoryKeyStore inner) : IKeyStore
    {
        private bool _isReplaced;

        public IDeviceKey GenerateDeviceKey() => inner.GenerateDeviceKey();

        public IDeviceKey? LoadDeviceKey() => _isReplaced ? inner.LoadDeviceKey() : throw new InvalidOperationException("cleared");

        public void SaveDeviceKey(IDeviceKey key)
        {
            inner.SaveDeviceKey(key);
            _isReplaced = true;
        }

        public StoredAccountKey? LoadAccountKey() => inner.LoadAccountKey();

        public void SaveAccountKey(StoredAccountKey key) => inner.SaveAccountKey(key);

        public void DeleteAll() => inner.DeleteAll();
    }
}
