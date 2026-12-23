using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>Another device lets this one in (docs/E2E.md §5.3).</summary>
public class PairingTests
{
    [Fact]
    public void Both_devices_show_the_same_code_and_the_new_one_opens_the_vaults() => UiThread.Run(async () =>
    {
        var (approver, newcomer, host) = await StartAsync();
        await using var a = approver;
        await using var b = newcomer;
        using var request = newcomer.Session.CreatePairingRequest();
        using var approval = await MeetAsync(approver, request);
        var code = Assert.IsType<PairingState.ShowCode>(request.State).Code;
        Assert.Equal(code, Assert.IsType<PairingState.Confirm>(approval.State).Code);
        Assert.Equal(6, code.Count(char.IsAsciiDigit));
        Assert.Equal("Fixture PC", approval.Request.DeviceName);

        await approval.ApproveAsync();
        Assert.IsType<PairingState.Approved>(approval.State);
        await UiThread.Until(() => request.State is PairingState.Approved);
        Assert.Equal(AccountState.Ready, newcomer.Session.State);
        await newcomer.SyncAsync();
        Assert.NotNull(await newcomer.HostAsync(host));
    });

    [Fact]
    public void A_denied_request_tells_the_new_device() => UiThread.Run(async () =>
    {
        var (approver, newcomer, _) = await StartAsync();
        await using var a = approver;
        await using var b = newcomer;
        using var request = newcomer.Session.CreatePairingRequest();
        using var approval = await MeetAsync(approver, request);
        await approval.DenyAsync();
        Assert.IsType<PairingState.Denied>(approval.State);
        await UiThread.Until(() => request.State is PairingState.Failed { Error: SyncError.PairingDenied });
        Assert.Equal(AccountState.NeedsDeviceApproval, newcomer.Session.State);
    });

    [Fact]
    public void A_request_that_changed_after_the_code_was_compared_is_not_granted() => UiThread.Run(async () =>
    {
        var (approver, newcomer, _) = await StartAsync();
        await using var a = approver;
        await using var b = newcomer;
        using var request = newcomer.Session.CreatePairingRequest();
        using var approval = await MeetAsync(approver, request);
        lock (approver.Server.Gate)
        {
            approver.Server.TamperPairing(entry => entry with { DevicePublicKey = Harness.StrangerKey() });
        }

        await approval.ApproveAsync();
        Assert.Equal(SyncError.CommitmentMismatch, Assert.IsType<PairingState.Failed>(approval.State).Error);
        Assert.Null(approver.Server.Devices[newcomer.DeviceId].Grant);
    });

    [Fact]
    public void An_approved_device_without_its_key_is_told_what_to_do() => UiThread.Run(async () =>
    {
        var (first, second, _) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        await second.Session.DisposeAsync();
        second.KeyStore.DeleteAll();
        await second.RelaunchAsync();
        Assert.Equal(AccountState.NeedsDeviceApproval, second.Session.State);
        using (var refused = second.Session.CreatePairingRequest())
        {
            await refused.StartAsync();
            var failure = Assert.IsType<PairingState.Failed>(refused.State);
            Assert.Equal(SyncError.DeviceKeyLost, failure.Error);
            Assert.Contains("recovery key, or sign out", failure.Message, StringComparison.Ordinal);
        }

        // What the message says works: as a new device it can be approved.
        await second.Session.SignOutAsync();
        await second.SignInAsync();
        using var request = second.Session.CreatePairingRequest();
        using var approval = await MeetAsync(first, request);
        await approval.ApproveAsync();
        await UiThread.Until(() => request.State is PairingState.Approved);
        Assert.Equal(AccountState.Ready, second.Session.State);
    });

    private static async Task<(TestDevice Approver, TestDevice Newcomer, Host Host)> StartAsync()
    {
        var server = new FakeServer();
        var (approver, _) = await Harness.AccountAsync(server);
        var host = Harness.NewHost(await approver.VaultAsync());
        await approver.Repository.SaveAsync(host);
        await approver.SyncAsync();
        var newcomer = new TestDevice(server, "alice@example.com");
        await newcomer.SignInAsync();
        return (approver, newcomer, host);
    }

    /// <summary>Until both sides show a code.</summary>
    internal static async Task<PairingApprovalFlow> MeetAsync(AppDevice approver, PairingRequestFlow request)
    {
        _ = request.StartAsync();
        IReadOnlyList<ApiPairingRequest> open = [];
        while (open.Count == 0)
        {
            await Task.Delay(5);
            open = await approver.Session.GetPairingRequestsAsync();
        }

        var approval = approver.Session.CreatePairingApproval(open[0]);
        await approval.StartAsync();
        await UiThread.Until(() => request.State is PairingState.ShowCode && approval.State is PairingState.Confirm);
        return approval;
    }
}
