using System.Net;
using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>The real API client and the sync engine together, over HTTP on this computer.</summary>
public class HttpSyncTests
{
    private const string PutItem = "PUT /vaults/:id/items/:itemId";

    [Fact]
    public async Task Two_devices_of_one_member_follow_each_other_through_the_events()
    {
        await using var copera = await HttpCopera.StartAsync();
        var (first, second, vault) = await HttpDevice.TwoDevicesAsync(copera);
        await using var a = first;
        await using var b = second;
        Assert.Equal(HttpStatusCode.OK, await first.LastPage);
        var host = Harness.NewHost(vault);
        await first.Repository.SaveAsync(host);
        await SeesAsync(second, host, "Original");
        await second.EditAsync(host, item => item with { Label = "Renamed" });
        await SeesAsync(first, host, "Renamed");
        await first.Repository.RemoveAsync([host.Id], vault.Id);
        await SeesAsync(second, host, null);
        Assert.Equal((0, 0), (copera.Refreshes, copera.Replays));
    }

    [Fact]
    public async Task Two_people_share_a_vault_until_one_loses_access()
    {
        await using var copera = await HttpCopera.StartAsync();
        await using var owner = await HttpDevice.SetUpAsync(copera, "owner@example.com");
        await using var member = await HttpDevice.SetUpAsync(copera, "member@example.com");
        await Harness.UntilAsync(() => copera.OpenStreams == 2);
        var vault = await owner.Repository.CreateSharedVaultAsync("Team");
        await owner.Repository.AddAccessAsync(vault.Id, ApiPrincipalType.User, member.UserId, ApiRole.Editor);
        await Harness.UntilAsync(() => member.Repository.GetStatus(vault.Id)?.Phase == VaultPhase.Synced);

        var host = Harness.NewHost(vault);
        await member.Repository.SaveAsync(host);
        await SeesAsync(owner, host, "Original");
        await owner.EditAsync(host, item => item with { Label = "From the owner" });
        await SeesAsync(member, host, "From the owner");

        await owner.Repository.RemoveAccessAsync(vault.Id, ApiPrincipalType.User, member.UserId);
        await Harness.UntilAsync(() => member.Repository.GetStatus(vault.Id) is null);
        await Harness.UntilAsync(() => copera.Server.VaultOf(vault.Id) is { KeyVersion: 2, RotationPending: false });
        await owner.EditAsync(host, item => item with { Label = "After the rotation" });
        await Harness.UntilAsync(() => owner.Repository.GetStatus(vault.Id)!.PendingChanges == 0);
        Assert.Equal(2, copera.Server.VaultOf(vault.Id).Items[host.Id.ToString()].KeyVersion);
    }

    [Fact]
    public void A_new_device_is_approved_by_another_one() => UiThread.Run(async () =>
    {
        await using var copera = await HttpCopera.StartAsync();
        await using var approver = await HttpDevice.SetUpAsync(copera, "alice@example.com");
        await using var newcomer = new HttpDevice(copera, "alice@example.com");
        await newcomer.SignInAsync();
        using var request = newcomer.Session.CreatePairingRequest();
        using var approval = await PairingTests.MeetAsync(approver, request);
        await approval.ApproveAsync();
        await UiThread.Until(() => request.State is PairingState.Approved);
        Assert.Equal(AccountState.Ready, newcomer.Session.State);
    });

    [Fact]
    public async Task A_stream_that_breaks_is_opened_again_and_what_was_missed_arrives()
    {
        await using var copera = await HttpCopera.StartAsync();
        var (first, second, vault) = await HttpDevice.TwoDevicesAsync(copera);
        await using var a = first;
        await using var b = second;
        var streams = copera.CountOf("GET /events");
        copera.OnRequest = route => route == "GET /events" ? FakeServer.Fail(503, ApiErrorCode.WriteConflict) : null;
        copera.DropStreams();
        await Harness.UntilAsync(() => copera.CountOf("GET /events") >= streams + 4);
        await second.SyncAsync(); // The round its last connection asked for may still be running, and would bring the item.
        var host = Harness.NewHost(vault);
        await first.Repository.SaveAsync(host);
        await Harness.UntilAsync(() => copera.Server.Writes.Count == 1 && copera.CountOf("GET /events") >= streams + 8);
        Assert.Null(await second.HostAsync(host));
        copera.OnRequest = null;
        await SeesAsync(second, host, "Original");
        await Harness.UntilAsync(() => copera.OpenStreams == 2);
    }

    [Fact]
    public async Task Tokens_that_expire_in_the_middle_of_a_sync_are_renewed_once()
    {
        await using var copera = await HttpCopera.StartAsync();
        await using var device = await HttpDevice.SetUpAsync(copera, "alice@example.com");
        await Harness.UntilAsync(() => copera.OpenStreams == 1);
        var vault = await device.VaultAsync();
        var puts = 0;
        copera.OnRequest = route =>
        {
            if (route == PutItem && Interlocked.Increment(ref puts) == 2)
            {
                copera.ExpireAccessTokens(); // This request gets the 401, and so does the stream that opens again.
            }

            return null;
        };
        var hosts = Enumerable.Range(0, 4).Select(index => Harness.NewHost(vault, $"Host {index}")).ToList();
        foreach (var host in hosts)
        {
            await device.Repository.SaveAsync(host);
        }

        await device.SyncAsync();
        await Harness.UntilAsync(() => copera.OpenStreams == 1);
        Assert.Equal(hosts.Select(host => host.Id.ToString()).Order(), copera.Server.VaultOf(vault.Id).Items.Keys.Order());
        Assert.Contains(copera.Calls, call => call is { Route: PutItem, Status: 401 });
        Assert.Equal((1, 0), (copera.Refreshes, copera.Replays));
        Assert.Equal((VaultPhase.Synced, 0), StatusOf(device, vault));
    }

    [Theory]
    [InlineData(429, ApiErrorCode.RateLimited)]
    [InlineData(503, ApiErrorCode.WriteConflict)]
    public async Task A_refresh_that_fails_for_now_keeps_the_sign_in(int status, ApiErrorCode code)
    {
        await using var copera = await HttpCopera.StartAsync();
        await using var device = await HttpDevice.SetUpAsync(copera, "alice@example.com");
        await Harness.UntilAsync(() => copera.OpenStreams == 1);
        var vault = await device.VaultAsync();
        var before = copera.CountOf("POST /oauth/token");
        copera.OnRequest = route => route == "POST /oauth/token" ? FakeServer.Fail(status, code) : null;
        copera.ExpireAccessTokens();
        var host = Harness.NewHost(vault);
        await device.Repository.SaveAsync(host);
        await Harness.UntilAsync(() => copera.CountOf("POST /oauth/token") >= before + 2);
        Assert.Equal((AccountState.Ready, true), (device.Session.State, device.Api.IsSignedIn));
        copera.OnRequest = null;
        await Harness.UntilAsync(() => StatusOf(device, vault) == (VaultPhase.Synced, 0));
        Assert.Equal((1, 0), (copera.Refreshes, copera.Replays));
    }

    [Fact]
    public async Task A_sign_in_that_Copera_ended_is_resumed_without_pairing()
    {
        await using var copera = await HttpCopera.StartAsync();
        await using var device = await HttpDevice.SetUpAsync(copera, "alice@example.com");
        await Harness.UntilAsync(() => copera.OpenStreams == 1);
        var vault = await device.VaultAsync();
        var deviceId = device.DeviceId;
        copera.OnRequest = route => route == PutItem ? FakeServer.Fail(503, ApiErrorCode.WriteConflict) : null;
        var host = Harness.NewHost(vault);
        await device.Repository.SaveAsync(host);
        await device.SyncAsync();
        lock (copera.Server.Gate)
        {
            copera.Server.RevokeGrant(deviceId);
        }

        await Harness.UntilAsync(() => device.Session.State == AccountState.SignedOut);
        Assert.False(device.Api.IsSignedIn);
        copera.OnRequest = null;
        await device.SignInAsync();
        Assert.Equal((AccountState.Ready, deviceId), (device.Session.State, device.DeviceId));
        await Harness.UntilAsync(() => StatusOf(device, vault) == (VaultPhase.Synced, 0));
        Assert.True(copera.Server.VaultOf(vault.Id).Items.ContainsKey(host.Id.ToString()));
    }

    [Fact]
    public async Task An_edit_over_a_newer_revision_gets_a_409_and_is_merged()
    {
        await using var copera = await HttpCopera.StartAsync();
        var (first, second, vault) = await HttpDevice.TwoDevicesAsync(copera);
        await using var a = first;
        await using var b = second;
        var host = Harness.NewHost(vault);
        await first.Repository.SaveAsync(host);
        await SeesAsync(second, host, "Original");
        copera.IsDeaf = true;
        await first.EditAsync(host, item => item with { Port = 2200 });
        await first.SyncAsync();
        await second.EditAsync(host, item => item with { Username = "pushed" });
        await Harness.UntilAsync(() => second.Repository.GetStatus(vault.Id)!.PendingChanges == 0);
        Assert.Contains(copera.Calls, call => call is { Route: PutItem, Status: 409 });
        await first.SyncAsync();
        Assert.True(await first.HostAsync(host) is { Port: 2200, Username: "pushed" });
    }

    [Fact]
    public async Task An_edit_under_a_replaced_key_gets_a_409_and_is_sealed_again()
    {
        await using var copera = await HttpCopera.StartAsync();
        var (first, second, _) = await HttpDevice.TwoDevicesAsync(copera);
        await using var a = first;
        await using var b = second;
        var vault = await first.Repository.CreateSharedVaultAsync("Team");
        await Harness.UntilAsync(() => second.Repository.GetStatus(vault.Id)?.Phase == VaultPhase.Synced);
        copera.IsDeaf = true;
        await first.Repository.RotateKeysAsync(vault.Id);
        var host = Harness.NewHost(vault);
        await second.Repository.SaveAsync(host);
        await Harness.UntilAsync(() => second.Repository.GetStatus(vault.Id)!.PendingChanges == 0);
        Assert.Contains(copera.Calls, call => call is { Route: PutItem, Status: 409 });
        Assert.Equal(2, copera.Server.VaultOf(vault.Id).Items[host.Id.ToString()].KeyVersion);
    }

    [Fact]
    public async Task Retry_After_is_obeyed_even_when_the_stream_reconnects()
    {
        await using var copera = await HttpCopera.StartAsync();
        await using var device = await HttpDevice.SetUpAsync(copera, "alice@example.com");
        await Harness.UntilAsync(() => copera.OpenStreams == 1);
        var vault = await device.VaultAsync();
        var refusals = 0;
        copera.OnRequest = route => route == PutItem && Interlocked.Increment(ref refusals) == 1
            ? new ApiException(429, ApiErrorCode.RateLimited) { RetryAfter = TimeSpan.FromSeconds(1) }
            : null;
        await device.Repository.SaveAsync(Harness.NewHost(vault));
        await Harness.UntilAsync(() => copera.CountOf(PutItem) == 1);
        copera.DropStreams();
        await Harness.UntilAsync(() => StatusOf(device, vault) == (VaultPhase.Synced, 0));
        var puts = copera.Calls.Where(call => call.Route == PutItem).ToList();
        Assert.Equal([429, 200], puts.Select(call => call.Status));
        Assert.InRange(puts[1].At - puts[0].At, 950, 9_000);
        Assert.True(copera.CountOf("GET /events") > 1);
    }

    [Fact]
    public async Task A_write_whose_answer_was_lost_is_not_doubled()
    {
        await using var copera = await HttpCopera.StartAsync();
        var (first, second, vault) = await HttpDevice.TwoDevicesAsync(copera);
        await using var a = first;
        await using var b = second;
        var losses = 0;
        copera.LosesAnswer = route => route == PutItem && Interlocked.Increment(ref losses) == 1;
        var host = Harness.NewHost(vault);
        await first.Repository.SaveAsync(host);
        await Harness.UntilAsync(() => Volatile.Read(ref losses) == 1);
        await first.SyncAsync();
        await SeesAsync(second, host, "Original");
        Assert.Equal((VaultPhase.Synced, 0), StatusOf(first, vault));
        Assert.Single((await first.Repository.GetSnapshotAsync(vault.Id)).Hosts);
        Assert.Single((await second.Repository.GetSnapshotAsync(vault.Id)).Hosts);
    }

    private static (VaultPhase Phase, int Pending) StatusOf(HttpDevice device, Vault vault) =>
        device.Repository.GetStatus(vault.Id) is { } status ? (status.Phase, status.PendingChanges) : (VaultPhase.Offline, -1);

    /// <summary>Nobody asks for a sync here: the events do. <c>null</c>: it is gone.</summary>
    private static async Task SeesAsync(HttpDevice device, Host host, string? label)
    {
        var deadline = Environment.TickCount64 + 10_000;
        while ((await device.HostAsync(host))?.Label != label)
        {
            Assert.True(Environment.TickCount64 < deadline, $"never saw {label ?? "the deletion"}");
            await Task.Delay(5);
        }
    }
}
