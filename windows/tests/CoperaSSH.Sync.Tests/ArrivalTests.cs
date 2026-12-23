using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>When the originals of items copied into an account may be deleted: once the server has them all.</summary>
public class ArrivalTests
{
    [Fact]
    public async Task Items_have_arrived_only_once_the_server_accepted_them_and_their_tags()
    {
        using var directory = new TempDirectory();
        var (device, _) = await Harness.AccountAsync(new FakeServer(), cacheDirectory: directory.Path);
        await using var a = device;
        var vault = await device.VaultAsync();
        device.Api.IsDeaf = true;
        device.Api.IsOffline = true;
        var host = Harness.NewHost(vault);
        await device.Repository.SaveAsync(host);
        await device.Repository.AddTagAsync("staging", vault.Id);
        await device.SyncAsync();
        Assert.Equal(2, (await ReportAsync(device, vault, host)).Waiting.Count);
        await device.RelaunchAsync();
        Assert.Equal(2, (await ReportAsync(device, vault, host)).Waiting.Count);

        device.Api.IsOffline = false;
        await device.SyncAsync();
        Assert.True((await ReportAsync(device, vault, host)).IsComplete);

        device.Api.IsOffline = true;
        await device.Repository.SaveAsync(host with { Label = "Copied again" });
        Assert.Equal([host.Id], (await ReportAsync(device, vault, host)).Waiting); // The server has another version.
    }

    [Fact]
    public async Task A_refused_item_has_not_arrived_until_it_is_accepted()
    {
        var (device, _) = await Harness.AccountAsync(new FakeServer());
        await using var a = device;
        var vault = await device.VaultAsync();
        var host = Harness.NewHost(vault);
        device.Server.WriteFailure = FakeServer.Fail(413, ApiErrorCode.LimitExceeded);
        await device.Repository.SaveAsync(host);
        await device.SyncAsync();
        var report = await ReportAsync(device, vault, host);
        Assert.False(report.IsComplete);
        Assert.Equal([host.Id], report.Refused);

        device.Server.WriteFailure = null;
        await device.Repository.SendOrphanedChangesAsync(vault.Id, only: [ItemId.NewId()]);
        await device.SyncAsync();
        Assert.Equal([host.Id], (await ReportAsync(device, vault, host)).Refused);
        await device.Repository.SendOrphanedChangesAsync(vault.Id, only: [host.Id]);
        await device.SyncAsync();
        Assert.True((await ReportAsync(device, vault, host)).IsComplete);
    }

    [Fact]
    public async Task An_item_discarded_before_the_server_had_it_is_missing()
    {
        var (device, _) = await Harness.AccountAsync(new FakeServer());
        await using var a = device;
        var vault = await device.VaultAsync();
        var host = Harness.NewHost(vault);
        device.Server.WriteFailure = FakeServer.Fail(413, ApiErrorCode.LimitExceeded);
        await device.Repository.SaveAsync(host);
        await device.SyncAsync();
        var refused = Assert.Single(await device.Repository.GetOrphanedChangesAsync());
        await device.Repository.DiscardOrphanedChangesAsync(vault.Id, [.. refused.Changes.Select(change => change.Id)]);
        await device.SyncAsync();
        Assert.Equal([host.Id], (await ReportAsync(device, vault, host)).Missing);
    }

    [Fact]
    public async Task An_item_deleted_in_the_account_after_it_arrived_does_not_come_back()
    {
        var (device, _) = await Harness.AccountAsync(new FakeServer());
        await using var a = device;
        var vault = await device.VaultAsync();
        var host = Harness.NewHost(vault);
        await device.Repository.SaveAsync(host);
        await device.SyncAsync();
        await device.Repository.RemoveAsync([host.Id], vault.Id);
        await device.SyncAsync();
        Assert.True((await ReportAsync(device, vault, host)).IsComplete);
    }

    [Fact]
    public async Task An_item_from_outside_is_saved_only_over_the_version_it_knows()
    {
        var (device, _) = await Harness.AccountAsync(new FakeServer());
        await using var a = device;
        var vault = await device.VaultAsync();
        var host = Harness.NewHost(vault);
        var first = await device.Repository.AddAsync(host, null);
        Assert.NotNull(first);
        Assert.Null(await device.Repository.AddAsync(host with { Label = "Second" }, null));
        await device.SyncAsync();
        Assert.Equal(first, (await ReportAsync(device, vault, host)).Versions[host.Id]); // The server has it as it was saved.
        var second = await device.Repository.AddAsync(host with { Label = "Second" }, first);
        await device.SyncAsync();
        Assert.Equal("Second", (await device.HostAsync(host))!.Label);

        await device.EditAsync(host, one => one with { Label = "In the app" });
        Assert.Null(await device.Repository.AddAsync(host, second));
        Assert.Equal("In the app", (await device.HostAsync(host))!.Label);
        await device.Repository.RemoveAsync([host.Id], vault.Id);
        await device.SyncAsync();
        Assert.Empty((await ReportAsync(device, vault, host)).Versions);
    }

    /// <summary>What tells an edit that never arrived from the version before it.</summary>
    [Fact]
    public async Task The_version_of_the_server_is_the_one_it_accepted()
    {
        var (device, fresh, vault) = await Harness.TwoDevicesAsync();
        await using var a = device;
        await using var b = fresh;
        var host = Harness.NewHost(vault);
        var first = await device.Repository.AddAsync(host, null);
        await device.SyncAsync();
        device.Server.WriteFailure = FakeServer.Fail(413, ApiErrorCode.LimitExceeded);
        var second = await device.Repository.AddAsync(host with { Label = "Second" }, first);
        await device.SyncAsync();
        Assert.NotEqual(first, second);
        Assert.Equal(second, (await ReportAsync(device, vault, host)).Versions[host.Id]);
        await fresh.SyncAsync();
        Assert.Equal(first, (await ReportAsync(fresh, vault, host)).Versions[host.Id]);
        var refused = Assert.Single(await device.Repository.GetOrphanedChangesAsync());
        await device.Repository.DiscardOrphanedChangesAsync(vault.Id, [.. refused.Changes.Select(change => change.Id)]);
        Assert.Equal(first, (await ReportAsync(device, vault, host)).Versions[host.Id]);
    }

    /// <summary>Unlike an edit in the app, which is merged: here nobody knows which side is newer.</summary>
    [Fact]
    public async Task An_item_from_outside_gives_way_to_what_someone_else_wrote()
    {
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        var added = Harness.NewHost(vault, "New");
        var known = Harness.NewHost(vault, "One");
        var version = await first.Repository.AddAsync(known, null);
        await first.SyncAsync();
        await second.SyncAsync();

        first.Api.IsDeaf = true;
        first.Api.IsOffline = true;
        await first.Repository.AddAsync(added, null);
        await first.Repository.AddAsync(known with { Label = "Two" }, version);
        await second.Repository.SaveAsync(added with { Label = "Theirs" });
        await second.EditAsync(known, one => one with { Username = "ops" });
        await second.SyncAsync();
        first.Api.IsOffline = false;
        foreach (var device in (TestDevice[])[first, second])
        {
            await device.SyncAsync();
            Assert.Equal("Theirs", (await device.HostAsync(added))!.Label);
            Assert.Equal(("One", "ops"), ((await device.HostAsync(known))!.Label, (await device.HostAsync(known))!.Username));
        }

        Assert.True((await first.Repository.GetArrivalAsync(vault.Id, [added.Id, known.Id])).IsComplete);
    }

    /// <summary>The first save arrived without an answer: the next one still goes on top of it.</summary>
    [Fact]
    public async Task An_item_from_outside_is_not_overtaken_by_itself()
    {
        var (device, _) = await Harness.AccountAsync(new FakeServer());
        await using var a = device;
        var vault = await device.VaultAsync();
        device.Api.IsDeaf = true;
        device.Api.IsOffline = true;
        var host = Harness.NewHost(vault);
        var first = await device.Repository.AddAsync(host, null);
        device.Api.LoseAnswerOf = nameof(ISyncApi.PutItemAsync);
        device.Server.OnWrite = () => device.Api.IsOffline = true;
        device.Api.IsOffline = false;
        await device.SyncAsync();
        Assert.True(device.Api.IsOffline);
        device.Server.OnWrite = null;
        Assert.NotNull(await device.Repository.AddAsync(host with { Label = "Second" }, first));
        device.Api.IsOffline = false;
        await device.SyncAsync();
        Assert.Equal("Second", (await device.HostAsync(host))!.Label);
        Assert.True((await ReportAsync(device, vault, host)).IsComplete);
    }

    /// <summary>Whose a vault is comes from the server, not from what this device saw last.</summary>
    [Fact]
    public async Task A_vault_is_only_this_users_until_someone_else_has_access()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        Assert.Equal(new VaultStanding(IsOwner: true, IsShared: false, IsUntouched: true), await owner.Repository.GetStandingAsync(shared.Id));
        await shared.SaveAsync(owner);
        Assert.Equal(new VaultStanding(IsOwner: true, IsShared: false, IsUntouched: false), await owner.Repository.GetStandingAsync(shared.Id));

        // A team without anybody else in it counts as well.
        var empty = await owner.Repository.CreateSharedVaultAsync("Empty");
        ObjectId team = default;
        shared.OnServer(server => team = server.CreateTeam("Ops"));
        await owner.Repository.AddAccessAsync(empty.Id, ApiPrincipalType.Team, team, ApiRole.Viewer);
        Assert.Equal(new VaultStanding(IsOwner: true, IsShared: true, IsUntouched: true), await owner.Repository.GetStandingAsync(empty.Id));

        await using var other = await shared.AddAsync("other", ApiRole.Manager);
        Assert.True((await owner.Repository.GetStandingAsync(shared.Id)).IsShared);
        Assert.Equal(new VaultStanding(IsOwner: false, IsShared: true, IsUntouched: false), await other.Repository.GetStandingAsync(shared.Id));
        Assert.False((await other.Repository.GetStandingAsync((await other.VaultAsync()).Id)).IsOwner);
        owner.Api.IsOffline = true;
        await Assert.ThrowsAnyAsync<Exception>(() => owner.Repository.GetStandingAsync(empty.Id));
    }

    [Fact]
    public async Task Nothing_arrives_in_a_vault_the_user_does_not_have()
    {
        var (device, _) = await Harness.AccountAsync(new FakeServer());
        await using var a = device;
        await Assert.ThrowsAsync<VaultRepositoryException>(() => device.Repository.GetArrivalAsync(ObjectId.NewId(), []));
    }

    private static Task<ArrivalReport> ReportAsync(TestDevice device, Vault vault, Host host) =>
        device.Repository.GetArrivalAsync(vault.Id, [host.Id]);
}
