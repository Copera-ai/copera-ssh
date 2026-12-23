using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>First device, recovery key, sign-out and the sign-in rules (docs/E2E.md §4, §5).</summary>
public class AccountTests
{
    [Fact]
    public async Task The_first_device_sets_up_the_keys_and_gets_a_personal_vault()
    {
        var server = new FakeServer();
        await using var device = new TestDevice(server, "alice@example.com");
        await device.SignInAsync();
        Assert.Equal(AccountState.NeedsKeySetup, device.Session.State);
        Assert.Equal(("alice@example.com", FakeServer.WorkspaceName, false), (device.Session.User!.Email, device.Session.User.WorkspaceName, device.Session.User.HasKeys));
        Assert.Equal(ApiPlatform.Windows, server.Devices[device.DeviceId].Platform);

        var confirmation = await device.Session.BeginSetupAsync();
        Assert.Equal(13, confirmation.RecoveryKey.Split('-').Length);
        Assert.DoesNotContain(confirmation.RecoveryKey, confirmation.ToString(), StringComparison.Ordinal);
        var wrong = Harness.Groups(confirmation);
        wrong[confirmation.GroupsToConfirm[0]] = "!!!!";
        Assert.Equal(SyncError.RecoveryConfirmationMismatch, await Harness.ErrorOfAsync(() => device.Session.CompleteSetupAsync(wrong)));
        Assert.Null(server.UserOf("alice@example.com").Bundle);

        await device.Session.CompleteSetupAsync(Harness.Groups(confirmation).ToDictionary(group => group.Key, group => group.Value.ToLowerInvariant() + " "));
        Assert.Equal(AccountState.Ready, device.Session.State);
        Assert.True(device.Session.User!.HasKeys);
        await device.SyncAsync();
        Assert.Equal(VaultKind.Personal, Assert.Single(await device.Repository.GetVaultsAsync()).Kind);
        Assert.Single(server.Vaults);
    }

    [Fact]
    public async Task A_setup_whose_answer_was_lost_goes_on_with_the_same_keys()
    {
        var server = new FakeServer();
        await using var device = new TestDevice(server, "alice@example.com");
        await device.SignInAsync();
        var confirmation = await device.Session.BeginSetupAsync();
        device.Api.LoseAnswerOf = nameof(ISyncApi.PutKeyBundleAsync);
        await Assert.ThrowsAsync<ApiClientException>(() => device.Session.CompleteSetupAsync(Harness.Groups(confirmation)));
        Assert.NotNull(server.UserOf("alice@example.com").Bundle);
        await device.Session.CompleteSetupAsync(Harness.Groups(confirmation));
        Assert.Equal(AccountState.Ready, device.Session.State);
    }

    [Fact]
    public async Task A_second_device_opens_the_account_with_the_recovery_key()
    {
        var server = new FakeServer();
        var (first, recoveryKey) = await Harness.AccountAsync(server);
        await using var a = first;
        var host = Harness.NewHost(await first.VaultAsync());
        await first.Repository.SaveAsync(host);
        await first.SyncAsync();
        await using var second = new TestDevice(server, "alice@example.com");
        await second.SignInAsync();
        Assert.Equal(AccountState.NeedsDeviceApproval, second.Session.State);
        var typo = recoveryKey[..^1] + (recoveryKey[^1] == 'A' ? 'B' : 'A');
        Assert.Equal(SyncError.RecoveryKeyTypo, await Harness.ErrorOfAsync(() => second.Session.RecoverAsync(typo)));
        using var other = RecoveryKey.Generate();
        Assert.Equal(SyncError.WrongRecoveryKey, await Harness.ErrorOfAsync(() => second.Session.RecoverAsync(other.Encoded)));
        Assert.Equal(AccountState.NeedsDeviceApproval, second.Session.State);

        await second.Session.RecoverAsync(recoveryKey.ToLowerInvariant());
        await second.SyncAsync();
        Assert.NotNull(await second.HostAsync(host));
        Assert.NotNull(server.Devices[second.DeviceId].Grant);

        var (replaced, _) = await first.Session.RotateRecoveryKeyAsync();
        await using var third = new TestDevice(server, "alice@example.com");
        await third.SignInAsync();
        Assert.Equal(SyncError.WrongRecoveryKey, await Harness.ErrorOfAsync(() => third.Session.RecoverAsync(recoveryKey)));
        await third.Session.RecoverAsync(replaced);
        Assert.Equal(AccountState.Ready, third.Session.State);
    }

    [Fact]
    public async Task A_refused_consent_or_no_tokens_stay_signed_out()
    {
        var server = new FakeServer();
        await using var device = new TestDevice(server, email: null);
        await device.Session.RestoreAsync();
        Assert.Equal(AccountState.SignedOut, device.Session.State);
        var refused = await Assert.ThrowsAsync<SignInException>(device.SignInAsync);
        Assert.Equal(SignInError.Denied, refused.Error);
        Assert.Equal(AccountState.SignedOut, device.Session.State);
        Assert.Empty(server.Devices);
    }

    [Fact]
    public async Task Signing_out_warns_about_unsynced_changes_and_leaves_nothing_behind()
    {
        using var directory = new TempDirectory();
        var server = new FakeServer();
        var (device, _) = await Harness.AccountAsync(server, cacheDirectory: directory.Path);
        await using var a = device;
        var deviceId = device.DeviceId;
        device.Api.IsOffline = true;
        await device.Repository.SaveAsync(Harness.NewHost(await device.VaultAsync()));
        var refused = await Assert.ThrowsAsync<SyncException>(() => device.Session.SignOutAsync());
        Assert.Equal((SyncError.UnsyncedChanges, 1), (refused.Error, refused.Count));
        Assert.Equal(AccountState.Ready, device.Session.State);

        device.Api.IsOffline = false;
        var repository = device.Repository;
        await device.Session.SignOutAsync(force: true);
        Assert.Equal(AccountState.SignedOut, device.Session.State);
        Assert.Null(device.Session.Repository);
        Assert.Null(device.Session.User);
        Assert.Null(device.KeyStore.LoadAccountKey());
        Assert.Null(device.KeyStore.LoadDeviceKey());
        Assert.Empty(Directory.GetFiles(directory.Path));
        Assert.False(server.Devices.ContainsKey(deviceId));
        Assert.Equal(0, server.GrantCount);
        Assert.Equal(SyncError.Locked, await Harness.ErrorOfAsync(repository.SyncNowAsync));
        Assert.Equal(0, await device.Session.CountUnsyncedChangesAsync());
    }

    [Fact]
    public async Task The_same_member_goes_on_after_Copera_ended_the_sign_in()
    {
        var server = new FakeServer();
        var (device, _) = await Harness.AccountAsync(server);
        await using var a = device;
        var deviceId = device.DeviceId;
        device.Api.IsOffline = true;
        var host = Harness.NewHost(await device.VaultAsync(), "Only in the cache");
        await device.Repository.SaveAsync(host);
        await EndSignInAsync(device);
        Assert.NotNull(device.KeyStore.LoadAccountKey());
        Assert.Equal(1, await device.Session.CountUnsyncedChangesAsync());

        await device.SignInAsync();
        Assert.Equal(AccountState.Ready, device.Session.State);
        Assert.Equal(deviceId, device.DeviceId);
        Assert.Single(server.Devices);
        Assert.Equal(0, device.Api.CountOf(nameof(ISyncApi.CreatePairingAsync)));
        await device.SyncAsync();
        Assert.Contains(server.Writes, write => write.ItemId == host.Id.ToString());
    }

    [Fact]
    public async Task Another_member_on_the_same_PC_finds_nothing_of_the_first()
    {
        var server = new FakeServer();
        var (device, _) = await Harness.AccountAsync(server);
        await using var a = device;
        var (firstDevice, firstVault) = (device.DeviceId, await device.VaultAsync());
        device.Api.IsOffline = true;
        await device.Repository.SaveAsync(Harness.NewHost(firstVault));
        await EndSignInAsync(device);

        device.Api.Email = "bob@example.com";
        await device.SignInAsync();
        Assert.Equal(AccountState.NeedsSwitchConfirmation, device.Session.State);
        await device.Session.ContinueSwitchAsync();
        Assert.Equal(AccountState.NeedsKeySetup, device.Session.State);
        Assert.Null(device.Session.PendingSwitch);
        Assert.NotEqual(firstDevice, device.DeviceId);
        Assert.Null(device.KeyStore.LoadAccountKey());
        Assert.Null(device.KeyStore.LoadDeviceKey());
        Assert.Equal(0, await device.Session.CountUnsyncedChangesAsync());
        await device.Session.CompleteSetupAsync(Harness.Groups(await device.Session.BeginSetupAsync()));
        await device.SyncAsync();
        Assert.NotEqual(firstVault.Id, Assert.Single(await device.Repository.GetVaultsAsync()).Id);
    }

    [Fact]
    public async Task Another_member_is_not_asked_when_everything_was_synced()
    {
        var (device, _) = await Harness.AccountAsync(new FakeServer());
        await using var a = device;
        await EndSignInAsync(device);
        device.Api.Email = "bob@example.com";
        await device.SignInAsync();
        Assert.Equal(AccountState.NeedsKeySetup, device.Session.State);
        Assert.Null(device.KeyStore.LoadAccountKey());
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Cancelling_a_switch_leaves_the_first_member_as_they_were(bool isRestarted)
    {
        using var directory = new TempDirectory();
        var (device, _) = await Harness.AccountAsync(new FakeServer(), cacheDirectory: directory.Path);
        await using var a = device;
        var (deviceId, host) = await LeaveUnsyncedAsync(device);
        device.Api.Email = "bob@example.com";
        await device.SignInAsync();
        if (isRestarted)
        {
            await device.RelaunchAsync(); // The question stays, and the sign-in of one never opens the vaults of the other.
        }

        Assert.Equal(AccountState.NeedsSwitchConfirmation, device.Session.State);
        Assert.Null(device.Session.Repository);
        Assert.Equal(
            $"You have 1 unsynced change from alice@example.com ({FakeServer.WorkspaceName}). It will be deleted if you continue.",
            device.Session.PendingSwitch!.Message);
        Assert.DoesNotContain("alice", device.Session.PendingSwitch.ToString(), StringComparison.Ordinal);
        await device.Session.CancelSwitchAsync();
        Assert.Equal((AccountState.SignedOut, null, false), (device.Session.State, device.Session.PendingSwitch, device.Api.IsSignedIn));

        device.Api.Email = "alice@example.com";
        await device.SignInAsync();
        Assert.Equal((AccountState.Ready, deviceId), (device.Session.State, device.DeviceId));
        await device.SyncAsync();
        Assert.Contains(device.Server.Writes, write => write.ItemId == host.Id.ToString());
        await device.RelaunchAsync();
        Assert.Equal(AccountState.Ready, device.Session.State);
    }

    [Fact]
    public async Task Continuing_a_switch_offline_deletes_nothing()
    {
        var (device, _) = await Harness.AccountAsync(new FakeServer());
        await using var a = device;
        await LeaveUnsyncedAsync(device);
        device.Api.Email = "bob@example.com";
        await device.SignInAsync();
        device.Api.IsOffline = true;
        await Assert.ThrowsAsync<ApiClientException>(device.Session.ContinueSwitchAsync);
        Assert.Equal(AccountState.NeedsSwitchConfirmation, device.Session.State);
        Assert.NotNull(device.KeyStore.LoadAccountKey());
        Assert.Equal(1, await device.Session.CountUnsyncedChangesAsync());
    }

    [Fact]
    public async Task A_sign_in_that_stopped_before_the_member_was_known_does_not_open_the_cache()
    {
        using var directory = new TempDirectory();
        var (device, _) = await Harness.AccountAsync(new FakeServer(), cacheDirectory: directory.Path);
        await using var a = device;
        await LeaveUnsyncedAsync(device);
        device.Api.Email = "bob@example.com";
        device.Api.DropCallOf = nameof(ISyncApi.GetSessionAsync);
        await Assert.ThrowsAsync<ApiClientException>(device.SignInAsync);
        await device.RelaunchAsync();
        Assert.Equal(AccountState.NeedsSwitchConfirmation, device.Session.State);
        Assert.Equal(1, await device.Session.CountUnsyncedChangesAsync());
    }

    [Fact]
    public async Task A_revoked_device_needs_approval_again()
    {
        var (first, second, _) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        var secondId = second.DeviceId;
        Assert.Equal(2, (await first.Session.GetDevicesAsync()).Count);
        await first.Session.RevokeDeviceAsync(secondId);
        await Assert.ThrowsAsync<ApiClientException>(() => second.Session.GetDevicesAsync());
        await Harness.UntilAsync(() => second.Session.State == AccountState.SignedOut);
        await second.SignInAsync();
        Assert.Equal(AccountState.NeedsDeviceApproval, second.Session.State);
        Assert.NotEqual(secondId, second.DeviceId);
        await first.Session.RevokeDeviceAsync(first.DeviceId);
        Assert.Equal(AccountState.SignedOut, first.Session.State);
    }

    [Fact]
    public async Task Tokens_made_elsewhere_sign_in_without_a_browser()
    {
        var server = new FakeServer();
        var (first, _) = await Harness.AccountAsync(server);
        await using var a = first;
        await using var device = new TestDevice(server, email: null);
        await device.Session.SignInAsync(server.IssueGrant("alice@example.com").AccessToken, "refresh");
        Assert.Equal(AccountState.NeedsDeviceApproval, device.Session.State);
    }

    [Fact]
    public async Task Keys_that_are_not_the_accounts_do_not_unlock_it()
    {
        var server = new FakeServer();
        var (device, _) = await Harness.AccountAsync(server);
        await using var a = device;
        await EndSignInAsync(device);
        server.ReplaceIdentityKey(server.UserOf("alice@example.com").Id, Harness.StrangerKey());
        Assert.Equal(SyncError.KeysDoNotMatchAccount, await Harness.ErrorOfAsync(device.SignInAsync));
        Assert.Null(device.Session.Repository);
    }

    [Fact]
    public async Task The_app_opens_offline_from_a_cache_that_holds_nothing_readable()
    {
        const string Marker = "PLAINTEXT-MARKER-7731";
        using var directory = new TempDirectory();
        var (device, _) = await Harness.AccountAsync(new FakeServer(), cacheDirectory: directory.Path);
        await using var a = device;
        var vault = await device.VaultAsync();
        var host = Harness.NewHost(vault, Marker) with { Password = Marker, Tags = [Marker] };
        await device.Repository.SaveAsync(host);
        await device.SyncAsync();
        device.Api.IsOffline = true;
        var queued = Harness.NewHost(vault, Marker);
        await device.Repository.SaveAsync(queued);

        var calls = device.Api.CountOf(nameof(ISyncApi.GetSessionAsync));
        await device.RelaunchAsync();
        Assert.Equal(AccountState.Ready, device.Session.State);
        Assert.Equal(calls, device.Api.CountOf(nameof(ISyncApi.GetSessionAsync)));
        Assert.Equal("alice@example.com", device.Session.User!.Email);
        Assert.Equal(Marker, (await device.HostAsync(host))!.Password);
        Assert.NotNull(await device.HostAsync(queued));
        Assert.Equal(1, device.Repository.GetStatus(vault.Id)!.PendingChanges);
        await device.Session.DisposeAsync();
        var files = Directory.GetFiles(directory.Path);
        Assert.NotEmpty(files);
        Assert.All(files, path => Assert.False(SyncTests.Contains(File.ReadAllBytes(path), "MARKER"), path));

        device.Api.IsOffline = false;
        await device.RelaunchAsync();
        await device.SyncAsync();
        Assert.Equal(0, device.Repository.GetStatus(vault.Id)!.PendingChanges);
    }

    /// <summary>One change waits, and the sign-in is over.</summary>
    private static async Task<(ObjectId DeviceId, Host Host)> LeaveUnsyncedAsync(TestDevice device)
    {
        var deviceId = device.DeviceId;
        var host = Harness.NewHost(await device.VaultAsync());
        device.Api.IsOffline = true;
        await device.Repository.SaveAsync(host);
        await EndSignInAsync(device);
        return (deviceId, host);
    }

    /// <summary>Copera ends the sign-in; the app notices at its next call.</summary>
    private static async Task EndSignInAsync(TestDevice device)
    {
        lock (device.Server.Gate)
        {
            device.Server.RevokeGrant(device.DeviceId);
        }

        device.Api.IsOffline = false;
        await Assert.ThrowsAnyAsync<Exception>(() => device.Session.GetDevicesAsync());
        await Harness.UntilAsync(() => device.Session.State == AccountState.SignedOut);
        Assert.Null(device.Session.Repository);
        Assert.False(device.Api.IsSignedIn);
    }
}
