using System.Diagnostics;
using System.Security.Cryptography;
using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Sync;

namespace CoperaSSH.Smoke;

/// <summary>
/// One member with two devices, from sign-in to sign-out, in a vault of its own that is deleted at the end, also after a failure.
/// It prints no token, key, code, id, name or email.
/// </summary>
internal sealed class SmokeRun(
    ApiConfiguration configuration, SmokeFolder folder, Func<string, SmokeStores> openStores, IBrowserLauncher browser, ISmokeTerminal terminal)
{
    private const int MaxTries = 3;

    /// <summary>Less than the 30 seconds between two full syncs, which would hide events that do not arrive.</summary>
    private static readonly TimeSpan Patience = TimeSpan.FromSeconds(20);

    private int _failures;
    private CancellationToken _stop;

    /// <summary>Between two looks at a pairing. <c>null</c>: as the app.</summary>
    internal TimeSpan? PollInterval { get; init; }

    /// <returns>True when every step passed.</returns>
    internal async Task<bool> RunAsync(CancellationToken cancellationToken)
    {
        _stop = cancellationToken;
        terminal.Line($"Copera: {configuration.Origin}");
        await using var first = NewDevice("first device");
        await using var second = NewDevice("second device");
        try
        {
            await RunStepsAsync(first, second);
        }
        catch (StoppedException)
        {
            terminal.Line("The steps after this one were not run.");
        }

        _stop = CancellationToken.None;
        await CleanUpAsync(first, second);
        terminal.Line($"{first.Calls.Calls + second.Calls.Calls} calls. " + (_failures == 0 ? "Every step passed." : $"{_failures} failed."));
        return _failures == 0;
    }

    private SmokeDevice NewDevice(string name) => new(name, configuration, openStores(name), PollInterval, terminal.Line);

    private async Task RunStepsAsync(SmokeDevice first, SmokeDevice second)
    {
        await NeedAsync("sign in, first device", () => SignInAsync(first));
        await NeedAsync("the device is registered", () => CheckDeviceAsync(first, first));
        await UnlockAsync(first);
        await DeleteLeftoversAsync(first);

        Vault vault = null!;
        await NeedAsync("create a vault", async () => vault = await CreateVaultAsync(first));

        var group = new HostGroup { VaultId = vault.Id, Name = "Fictitious group", Username = "nobody" };
        var kept = new Host
        {
            VaultId = vault.Id,
            Address = "kept.example.com",
            Label = "Kept",
            ParentId = group.Id,
            Password = "fictitious",
            Tags = ["smoke"],
        };
        var removed = new Host { VaultId = vault.Id, Address = "removed.example.com", Label = "Removed" };
        await NeedAsync("add a group and two hosts", async () =>
        {
            await SaveAsync(first, group, kept, removed);
            await SyncAsync(first, vault);
            var live = (await EnvelopesAsync(first, vault)).Where(item => !item.Deleted).Select(item => item.Id);
            Expect(live.ToHashSet().IsSupersetOf([group.Id.ToString(), kept.Id.ToString(), removed.Id.ToString()]), "the server does not have them");
        });
        await TryAsync("edit a host", async () =>
        {
            kept = await EditAsync(first, kept, "Edited on the first device");
            Expect((await EnvelopeAsync(first, vault, kept.Id)).Rev == 2, "the edit is not the second version");
        });
        await TryAsync("delete a host", async () =>
        {
            await first.Repository.RemoveAsync([removed.Id], vault.Id);
            await SyncAsync(first, vault);
            Expect(await EnvelopeAsync(first, vault, removed.Id) is { Deleted: true, Blob: null }, "the server has no tombstone");
        });
        await TryAsync("delete an item that never existed (baseRev 0)", async () =>
        {
            var tombstone = await first.Api.DeleteItemAsync(vault.Id, ItemId.NewId(), 0, _stop);
            Expect(tombstone is { Deleted: true, Rev: 1 }, "the answer is not a tombstone at version 1");
        });
        await TryAsync("the same in a batch (baseRev 0)", async () =>
        {
            var batch = new ApiBatchRequest(KeyVersion(first, vault), [new ApiBatchOp(ItemId.NewId(), 0, null, Deleted: true)]);
            var answer = await first.Api.BatchAsync(vault.Id, batch, _stop);
            Expect(answer.Items is [{ Deleted: true, Rev: 1 }], "the answer is not a tombstone at version 1");
        });
        await TryAsync("sync after those deletes", () => SyncAsync(first, vault));

        terminal.Line("Now the second device. Choose the same member and workspace again.");
        await NeedAsync("sign in, second device", () => SignInAsync(second));
        await NeedAsync("the second device is registered", async () =>
        {
            Expect(second.Session.User!.UserId == first.Session.User!.UserId, "another member or workspace signed in");
            Expect(second.Session.User!.DeviceId != first.Session.User!.DeviceId, "both are the same device");
            await CheckDeviceAsync(second, first);
        });
        if (second.Session.State != AccountState.Ready)
        {
            await NeedAsync("pair the second device with the first", () => PairAsync(first, second));
        }

        await NeedAsync("the second device has the same items", async () =>
        {
            await SyncAsync(second, vault);
            await ExpectSameAsync(first, second, vault);
        });
        await TryAsync("an edit arrives on the other device by itself", async () =>
        {
            await UntilAsync(() => Task.FromResult(first.Calls.HasEventStream), "the first device has no event stream");
            kept = await EditAsync(second, kept, "Edited on the second device");
            await UntilAsync(async () => await FindAsync(first, kept) == kept.Label, "it did not arrive in time");
        });
        await TryAsync("rotate the keys", async () =>
        {
            var before = KeyVersion(first, vault);
            await first.Repository.RotateKeysAsync(vault.Id);
            await SyncAsync(first, vault);
            Expect(KeyVersion(first, vault) == before + 1, "the key version did not go up by one");
            Expect(
                (await EnvelopesAsync(first, vault)).Where(item => !item.Deleted).All(item => item.KeyVersion == before + 1),
                "an item is still under the previous key");
            await SyncAsync(second, vault);
            Expect(KeyVersion(second, vault) == before + 1, "the second device has the previous key");
            await ExpectSameAsync(first, second, vault);
        });
        await TryAsync("edit under the new key", async () =>
        {
            kept = await EditAsync(second, kept, "Edited after the rotation");
            await SyncAsync(first, vault);
            await ExpectSameAsync(first, second, vault);
        });
    }

    private async Task SignInAsync(SmokeDevice device)
    {
        await device.Session.RestoreAsync();
        if (device.Session.State == AccountState.SignedOut)
        {
            terminal.Line("Sign in with Copera in the browser.");
            await device.Session.SignInAsync(browser, _stop);
        }

        if (device.Session.State == AccountState.NeedsSwitchConfirmation)
        {
            await device.Session.CancelSwitchAsync();
            throw new SmokeException("an earlier run with another member left changes in the data folder: sign in as that member, or use a new one");
        }
    }

    private async Task CheckDeviceAsync(SmokeDevice device, SmokeDevice askedBy) =>
        Expect(
            (await askedBy.Session.GetDevicesAsync(_stop)).Any(entry => entry.Id == device.Session.User!.DeviceId),
            "the server does not list it");

    private async Task UnlockAsync(SmokeDevice device)
    {
        if (device.Session.State == AccountState.NeedsKeySetup)
        {
            terminal.Line("This member has no keys yet. This makes the real ones, for every app of this member, and they stay after the run.");
            await NeedAsync("first setup", async () =>
            {
                var confirmation = await device.Session.BeginSetupAsync();
                await RetryAsync(() => device.Session.CompleteSetupAsync(
                    terminal.ConfirmRecoveryKey(confirmation.RecoveryKey, confirmation.GroupsToConfirm)));
            });
        }
        else if (device.Session.State == AccountState.NeedsDeviceApproval)
        {
            await NeedAsync("open the account with the recovery key", () => RetryAsync(
                () => device.Session.RecoverAsync(terminal.AskSecret("Recovery key (it does not show):"))));
        }

        await NeedAsync("the account is unlocked", async () =>
        {
            await device.Repository.SyncNowAsync();
            Expect((await device.Repository.GetVaultsAsync()).Any(vault => vault.Kind == VaultKind.Personal), "there is no personal vault");
        });
    }

    /// <summary>After what a person mistyped.</summary>
    private async Task RetryAsync(Func<Task> work)
    {
        for (var attempt = 1; ; attempt++)
        {
            try
            {
                await work();
                return;
            }
            catch (SyncException exception) when (attempt < MaxTries && exception.Error is SyncError.RecoveryConfirmationMismatch
                or SyncError.RecoveryKeyTypo or SyncError.WrongRecoveryKey)
            {
                terminal.Line(exception.Message);
            }
        }
    }

    private async Task<Vault> CreateVaultAsync(SmokeDevice device)
    {
        var name = $"Smoke test {Convert.ToHexString(RandomNumberGenerator.GetBytes(8))}";
        folder.AddVaultName(name); // Before the vault: a lost answer may hide that it was made.
        var vault = await device.Repository.CreateSharedVaultAsync(name);
        await SyncAsync(device, vault);
        return vault;
    }

    /// <summary>Both codes are in this process, so it compares them, as a person does with two screens.</summary>
    private async Task PairAsync(SmokeDevice first, SmokeDevice second)
    {
        using var requester = second.Session.CreatePairingRequest();
        using var stopRequester = _stop.Register(requester.Dispose);
        var requesting = requester.StartAsync();
        ApiPairingRequest? request = null;

        // Only this one: another device of the member may be asking too.
        await UntilAsync(
            async () => (request = (await first.Session.GetPairingRequestsAsync(_stop))
                .FirstOrDefault(open => open.DeviceId == second.Session.User!.DeviceId)) is not null || requester.State is PairingState.Failed,
            "the first device does not see the request");
        ExpectNoFailure(requester);
        using var approver = first.Session.CreatePairingApproval(request!);
        using var stopApprover = _stop.Register(approver.Dispose);
        try
        {
            await approver.StartAsync().WaitAsync(Patience, _stop);
            ExpectNoFailure(approver);
            await UntilAsync(() => Task.FromResult(requester.State is not PairingState.Waiting), "the second device shows no code");
            ExpectNoFailure(requester);
            Expect(
                approver.State is PairingState.Confirm there && requester.State is PairingState.ShowCode here && there.Code == here.Code,
                "the codes are not the same");
        }
        catch
        {
            await approver.DenyAsync();
            throw;
        }

        await approver.ApproveAsync();
        ExpectNoFailure(approver);
        await requesting.WaitAsync(Patience, _stop);
        ExpectNoFailure(requester);
        Expect(second.Session.State == AccountState.Ready, "the second device is not unlocked");
    }

    private static void ExpectNoFailure(PairingFlow flow)
    {
        if (flow.State is PairingState.Failed failure)
        {
            throw new SmokeException($"pairing: {failure.Error}");
        }
    }

    private static async Task SaveAsync(SmokeDevice device, params VaultItem[] items)
    {
        foreach (var item in items)
        {
            await device.Repository.SaveAsync(item);
        }
    }

    private async Task<Host> EditAsync(SmokeDevice device, Host host, string label)
    {
        var snapshot = await device.Repository.GetSnapshotAsync(host.VaultId);
        var edited = (snapshot.Find<Host>(host.Id) ?? throw new SmokeException("the host is not there")) with { Label = label };
        await device.Repository.SaveAsync(edited);
        await SyncAsync(device, snapshot.Vault);
        return edited;
    }

    private static async Task<string?> FindAsync(SmokeDevice device, Host host) =>
        (await device.Repository.GetSnapshotAsync(host.VaultId)).Find<Host>(host.Id)?.Label;

    private static long KeyVersion(SmokeDevice device, Vault vault) =>
        device.Repository.GetInfo(vault.Id)?.KeyVersion ?? throw new SmokeException("the vault is not there");

    /// <summary>Until everything is sent and received. A round that starts meanwhile is waited for.</summary>
    private async Task SyncAsync(SmokeDevice device, Vault vault)
    {
        await device.Repository.SyncNowAsync();
        VaultSyncStatus? status = null;
        try
        {
            await UntilAsync(() => Task.FromResult((status = device.Repository.GetStatus(vault.Id))?.IsFullySynced == true), "");
        }
        catch (SmokeException)
        {
            var phase = status?.Phase.Kind.ToString() ?? "no vault";
            throw new SmokeException($"{device.Name} did not sync: {phase}, {status?.PendingChanges ?? 0} to send");
        }

        Expect(status!.RefusedChanges == 0 && status.UnreadableItems == 0, "changes were refused, or items do not open");
    }

    /// <summary>As the server has them, tombstones included.</summary>
    private async Task<IReadOnlyList<ApiItemEnvelope>> EnvelopesAsync(SmokeDevice device, Vault vault) =>
        (await device.Api.GetChangesAsync(vault.Id, 0, cancellationToken: _stop)).Items;

    private async Task<ApiItemEnvelope> EnvelopeAsync(SmokeDevice device, Vault vault, ItemId id) =>
        (await EnvelopesAsync(device, vault)).FirstOrDefault(item => item.Id == id.ToString())
        ?? throw new SmokeException("the server does not have the item");

    private static async Task ExpectSameAsync(SmokeDevice first, SmokeDevice second, Vault vault)
    {
        var (here, there) = (await ContentsAsync(first), await ContentsAsync(second));
        Expect(here.OfType<Host>().Count() == 1 && here.OfType<HostGroup>().Count() == 1, "the first device does not have one group and one host");
        Expect(here.SetEquals(there), "the two devices do not have the same items");

        // The dates are bookkeeping of each device.
        async Task<HashSet<VaultItem>> ContentsAsync(SmokeDevice device) =>
            [.. (await device.Repository.GetSnapshotAsync(vault.Id)).Items.Values.Select(item => item with { Metadata = default })];
    }

    private async Task DeleteLeftoversAsync(SmokeDevice device)
    {
        foreach (var name in folder.GetVaultNames())
        {
            await TryAsync("delete what an earlier run left", async () =>
            {
                if (!await DeleteVaultAsync(device, name))
                {
                    terminal.Line($"      \"{name}\" is not in this account. If another one was used then, look there.");
                }
            });
        }
    }

    /// <summary>By the exact name this program gave it, and only when this member owns it.</summary>
    private async Task<bool> DeleteVaultAsync(SmokeDevice device, string name)
    {
        await device.Repository.SyncNowAsync();
        var mine = (await device.Api.GetVaultsAsync(_stop)).FirstOrDefault(
            vault => vault.Name == name && vault.Kind == ApiVaultKind.Shared && vault.OwnerId == device.Session.User!.UserId);
        if (mine is not null)
        {
            await device.Repository.DeleteVaultAsync(mine.Id);
            Expect((await device.Api.GetVaultsAsync(_stop)).All(vault => vault.Id != mine.Id), "the server still has it");
        }

        folder.RemoveVaultName(name);
        return mine is not null;
    }

    private async Task CleanUpAsync(SmokeDevice first, SmokeDevice second)
    {
        if (folder.GetVaultNames() is { Count: > 0 } names && (first.Session.Repository ?? second.Session.Repository) is not null)
        {
            var device = first.Session.Repository is null ? second : first;
            foreach (var name in names)
            {
                await TryAsync("delete the vault", () => DeleteVaultAsync(device, name));
            }
        }

        foreach (var device in (SmokeDevice[])[second, first])
        {
            if (device.Api.IsSignedIn)
            {
                var id = device.Session.User?.DeviceId;
                await TryAsync($"sign out, {device.Name}", async () =>
                {
                    await device.Session.SignOutAsync(force: true);
                    Expect(
                        device == first || !first.Api.IsSignedIn || (await first.Session.GetDevicesAsync(_stop)).All(entry => entry.Id != id),
                        "the server still lists it");
                });
            }
        }

        if (folder.GetVaultNames() is { Count: > 0 } left)
        {
            terminal.Line($"Not deleted: {string.Join(", ", left)}. Run again with the same --data, or delete it in the app.");
        }
    }

    /// <summary>A step the ones after it depend on.</summary>
    private async Task NeedAsync(string name, Func<Task> work)
    {
        if (!await TryAsync(name, work))
        {
            throw new StoppedException();
        }
    }

    private async Task<bool> TryAsync(string name, Func<Task> work)
    {
        var clock = Stopwatch.StartNew();
        try
        {
            _stop.ThrowIfCancellationRequested();
            await work();
            terminal.Line($"PASS  {name} ({clock.ElapsedMilliseconds} ms)");
            return true;
        }
        catch (Exception exception)
        {
            _failures++;
            terminal.Line($"FAIL  {name}: {(_stop.IsCancellationRequested ? "stopped" : Describe(exception))}");
            return _stop.IsCancellationRequested ? throw new StoppedException() : false;
        }
    }

    /// <summary>Kinds and codes only: the text of a server or of the system may name people, ids or folders.</summary>
    private static string Describe(Exception exception) => exception switch
    {
        SmokeException => exception.Message,
        SyncException failure => failure.Error.ToString(),
        ApiException failure => $"{failure.Status} {failure.Code}",
        ApiClientException failure => failure.Error.ToString(),
        SignInException failure => $"{failure.Error} {failure.Status}".TrimEnd(),
        VaultCryptoException failure => failure.Error.ToString(),
        _ => exception.GetType().Name,
    };

    private static void Expect(bool condition, string otherwise)
    {
        if (!condition)
        {
            throw new SmokeException(otherwise);
        }
    }

    private async Task UntilAsync(Func<Task<bool>> condition, string otherwise)
    {
        var clock = Stopwatch.StartNew();
        while (!await condition())
        {
            Expect(clock.Elapsed < Patience, otherwise);
            await Task.Delay(100, _stop);
        }
    }

    private sealed class StoppedException : Exception;
}
