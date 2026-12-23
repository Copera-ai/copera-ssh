using CoperaSSH.Api;
using CoperaSSH.Core;

namespace CoperaSSH.Sync.Tests;

/// <summary>Calls the server may have applied without this device knowing (docs/E2E.md §5.4, docs/E2E-vaults.md §8.5).</summary>
public class LostAnswerTests
{
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task An_item_deleted_after_a_create_without_an_answer_stays_deleted(bool arrived)
    {
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        var host = Harness.NewHost(vault);
        await GoOfflineAsync(first);
        await first.Repository.SaveAsync(host);
        (first.Api.LoseAnswerOf, first.Api.DropCallOf) = arrived
            ? (nameof(ISyncApi.PutItemAsync), null)
            : ((string?)null, nameof(ISyncApi.PutItemAsync));
        first.Server.OnWrite = () => first.Api.IsOffline = true;
        first.Api.IsOffline = false;
        await first.SyncAsync();
        first.Server.OnWrite = null;
        first.Api.IsOffline = true;
        await first.Repository.RemoveAsync([host.Id], vault.Id);
        Assert.Equal(1, first.Repository.GetStatus(vault.Id)!.PendingChanges);

        first.Api.IsOffline = false;
        await first.SyncAsync();
        await second.SyncAsync();
        Assert.Null(await first.HostAsync(host));
        Assert.Null(await second.HostAsync(host));
        Assert.True(first.Server.VaultOf(vault.Id).Items[host.Id.ToString()].Deleted);
        Assert.Equal(0, first.Repository.GetStatus(vault.Id)!.PendingChanges);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task An_edit_undone_after_a_push_without_an_answer_stays_undone(bool isRotated)
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await using var member = await shared.AddAsync("member");
        var host = await shared.SaveAsync(member);
        await GoOfflineAsync(member);
        await member.EditAsync(host, item => item with { Label = "Wrong" });
        member.Api.LoseAnswerOf = nameof(ISyncApi.PutItemAsync);
        member.Server.OnWrite = () => member.Api.IsOffline = true;
        member.Api.IsOffline = false;
        await member.SyncAsync();
        member.Server.OnWrite = null;
        Assert.Equal(2, shared.State.Items[host.Id.ToString()].Rev);
        if (isRotated)
        {
            await owner.Repository.RotateKeysAsync(shared.Id); // The same bytes under another key.
        }

        await member.EditAsync(host, item => item with { Label = "Original" });
        member.Api.IsOffline = false;
        await member.SyncAsync();
        await owner.SyncAsync();
        Assert.Equal(("Original", "Original"), ((await member.HostAsync(host))!.Label, (await owner.HostAsync(host))!.Label));
        Assert.Equal(0, member.Repository.GetStatus(shared.Id)!.PendingChanges);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task A_recovery_key_change_without_an_answer_is_settled_at_once(bool arrived)
    {
        var server = new FakeServer();
        var (device, previous) = await Harness.AccountAsync(server);
        await using var a = device;
        (device.Api.LoseAnswerOf, device.Api.DropCallOf) = arrived
            ? (nameof(ISyncApi.PutRecoveryWrapAsync), null)
            : ((string?)null, nameof(ISyncApi.PutRecoveryWrapAsync));
        var change = await device.Session.RotateRecoveryKeyAsync();
        Assert.True(change.IsConfirmed);
        Assert.Equal(RecoveryKeyNotice.None, device.Repository.RecoveryKeyNotice);
        Assert.Equal((true, false), (await OpensAsync(server, change.RecoveryKey), await OpensAsync(server, previous)));
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task A_recovery_key_that_could_not_be_confirmed_is_shown_and_settled_by_a_later_sync(bool arrived)
    {
        using var directory = new TempDirectory();
        var server = new FakeServer();
        var (device, _) = await Harness.AccountAsync(server, cacheDirectory: directory.Path);
        await using var a = device;
        device.Api.IsDeaf = true;
        device.Api.AfterCall = name => device.Api.IsOffline |= name == nameof(ISyncApi.PutRecoveryWrapAsync);
        (device.Api.LoseAnswerOf, device.Api.DropCallOf) = arrived
            ? (nameof(ISyncApi.PutRecoveryWrapAsync), null)
            : ((string?)null, nameof(ISyncApi.PutRecoveryWrapAsync));
        var change = await device.Session.RotateRecoveryKeyAsync();
        Assert.False(change.IsConfirmed);
        Assert.DoesNotContain(change.RecoveryKey, change.ToString(), StringComparison.Ordinal);
        await device.RelaunchAsync();
        Assert.Equal(RecoveryKeyNotice.Unconfirmed, device.Repository.RecoveryKeyNotice);

        device.Api.AfterCall = null;
        device.Api.IsOffline = false;
        await device.SyncAsync();
        Assert.Equal(RecoveryKeyNotice.NewKeyWorks, device.Repository.RecoveryKeyNotice);
        Assert.True(await OpensAsync(server, change.RecoveryKey));
        await device.Repository.AcknowledgeRecoveryKeyNoticeAsync();
        Assert.Equal(RecoveryKeyNotice.None, device.Repository.RecoveryKeyNotice);
    }

    [Fact]
    public async Task A_recovery_key_changed_on_another_device_meanwhile_is_not_taken_for_ours()
    {
        var (first, second, _) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        RecoveryKeyChange? theirs = null;
        first.Api.DropCallOf = nameof(ISyncApi.PutRecoveryWrapAsync);
        first.Api.AfterCall = name =>
        {
            if (name == nameof(ISyncApi.PutRecoveryWrapAsync))
            {
                first.Api.AfterCall = null;
                theirs = second.Session.RotateRecoveryKeyAsync().GetAwaiter().GetResult();
            }
        };
        Assert.Equal(SyncError.RecoveryKeyChangedElsewhere, await Harness.ErrorOfAsync(() => first.Session.RotateRecoveryKeyAsync()));
        Assert.True(await OpensAsync(first.Server, theirs!.RecoveryKey));
    }

    [Fact]
    public async Task A_refused_recovery_key_change_leaves_the_previous_key_working()
    {
        var server = new FakeServer();
        var (device, previous) = await Harness.AccountAsync(server);
        await using var a = device;
        device.Api.IsOffline = true;
        await Assert.ThrowsAsync<ApiClientException>(() => device.Session.RotateRecoveryKeyAsync());
        Assert.Equal(RecoveryKeyNotice.None, device.Repository.RecoveryKeyNotice);
        Assert.True(await OpensAsync(server, previous));
    }

    /// <summary>No round of its own is on the way any more.</summary>
    private static async Task GoOfflineAsync(TestDevice device)
    {
        device.Api.IsDeaf = true;
        await device.SyncAsync();
        device.Api.IsOffline = true;
    }

    private static async Task<bool> OpensAsync(FakeServer server, string recoveryKey)
    {
        await using var device = new TestDevice(server, "alice@example.com");
        await device.SignInAsync();
        var failure = await Record.ExceptionAsync(() => device.Session.RecoverAsync(recoveryKey));
        Assert.True(failure is null or SyncException { Error: SyncError.WrongRecoveryKey });
        return failure is null;
    }
}
