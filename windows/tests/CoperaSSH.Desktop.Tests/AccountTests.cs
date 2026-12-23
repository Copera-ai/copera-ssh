using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Sync;
using CoperaSSH.Sync.Tests;

namespace CoperaSSH.Desktop.Tests;

public sealed class AccountTests
{
    [Fact]
    public void TheFirstLaunchAsksWhereToKeepTheVaults() => Run(async (_, app) =>
    {
        Assert.Equal(AccountScreen.Welcome, app.Screen);
        await app.Account.UseLocalOnlyAsync();
        Assert.Equal(AccountScreen.None, app.Screen);
        await app.RelaunchAsync();
        Assert.Equal(AccountScreen.None, app.Screen);
        Assert.False(app.Account.IsReady);
    });

    [Fact]
    public void ANewAccountShowsItsRecoveryKeyAndHasItTypedAgain() => Run(async (_, app) =>
    {
        await app.Account.SignInAsync();
        Assert.Equal(AccountScreen.RecoveryIntro, app.Screen);
        await app.Account.CreateRecoveryKeyAsync();
        Assert.Equal(AccountScreen.RecoveryKey, app.Screen);
        app.Account.ConfirmRecoveryKey(true);
        Assert.Equal(AccountScreen.RecoveryConfirm, app.Screen);

        var shown = app.Account.Recovery!;
        await app.Account.FinishSetupAsync(shown.GroupsToConfirm.ToDictionary(index => index, _ => "AAAA"));
        Assert.Equal(AccountScreen.RecoveryConfirm, app.Screen);
        Assert.NotNull(app.Account.Error);

        await app.Account.FinishSetupAsync(shown.GroupsToConfirm.ToDictionary(index => index, index => shown.RecoveryKey.Split('-')[index].ToLowerInvariant()));
        await AccountBench.UntilAsync(() => app.Screen == AccountScreen.None);
        Assert.Null(app.Account.Recovery);
        Assert.Equal(VaultKind.Personal, app.Main.Snapshot.Vault.Kind);
        Assert.Equal(app.Main.Store.Vaults.Single().Id, app.Main.Store.CurrentVaultId);
    });

    [Fact]
    public void ARefusedSignInSaysWhyAndCanBeTriedAgain() => Run(async (_, app) =>
    {
        app.Api.Email = null;
        await app.Account.SignInAsync();
        Assert.Equal(AccountScreen.SignIn, app.Screen);
        Assert.NotNull(app.Account.Error);
        app.Account.LeaveSignIn();
        Assert.Equal(AccountScreen.Welcome, app.Screen);
        Assert.Null(app.Account.Error);
    });

    [Fact]
    public void WhatIsOnThisPcMovesIntoTheAccount() => Run(async (_, app) =>
    {
        var (key, group, host) = await FillAsync(app);
        await app.SetUpAsync();
        await AccountBench.UntilAsync(() => !app.Account.MovesLocalItems);

        Assert.Null(app.Account.MoveProblem);
        Assert.Equal("3 items and 1 vault moved into your account.", app.Account.Notice);
        var vaults = await app.Account.Repository!.GetVaultsAsync();
        var personal = await app.Account.Repository.GetSnapshotAsync(vaults.Single(vault => vault.Kind == VaultKind.Personal).Id);
        Assert.Equal(key.Id, personal.Find<Host>(host.Id)!.KeyId);
        Assert.Equal(group.Id, personal.Find<Host>(host.Id)!.ParentId);
        Assert.Contains(vaults, vault => vault.Name == "Work");
        Assert.False(await LocalItems.HasAnyAsync(app.Local));
    });

    [Fact]
    public void AnItemTheServerRefusesKeepsTheVaultsOfThisPc() => Run(async (server, app) =>
    {
        await FillAsync(app);
        server.WriteFailure = FakeServer.Fail(413, ApiErrorCode.LimitExceeded);
        await app.SetUpAsync();
        await AccountBench.UntilAsync(() => app.Account.MoveProblem is not null);
        Assert.Equal(["Fixture key", "Servers", "app.example.com"], app.Account.MoveProblem!.Names);
        Assert.Null(app.Account.MoveProblem.Reason);
        Assert.Null(app.Account.Notice);
        await AssertStillHereAsync(app);

        await app.RelaunchAsync();
        await AccountBench.UntilAsync(() => app.Account.MoveProblem is not null);
        await AssertStillHereAsync(app);

        server.WriteFailure = null;
        foreach (var held in await app.Account.Repository!.GetOrphanedChangesAsync())
        {
            await app.Account.Repository.SendOrphanedChangesAsync(held.Vault.Id);
        }

        await app.Account.SyncAsync();
        await AssertMovedAsync(app);
        Assert.Null(app.Account.MoveProblem);
        Assert.Equal("3 items and 1 vault moved into your account.", app.Account.Notice);
    });

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void TryAgainSendsWhatWasRefusedAndKeepsLaterEdits(bool isEditRefused) => Run(async (server, app) =>
    {
        var (_, _, host) = await FillAsync(app);
        server.WriteFailure = FakeServer.Fail(413, ApiErrorCode.LimitExceeded);
        await app.SetUpAsync();
        await AccountBench.UntilAsync(() => app.Account.MoveProblem is not null);
        await app.Account.RetryMoveAsync();
        Assert.NotNull(app.Account.MoveProblem); // Refused once more.
        await AccountBench.UntilAsync(() => app.Main.Sharing.RefusalOf(app.Account.MoveProblem!) is not null);
        var refusal = app.Main.Sharing.RefusalOf(app.Account.MoveProblem!);
        Assert.Contains("full", refusal, StringComparison.Ordinal);
        var message = AccountText.MoveMessage(app.Account.MoveProblem!, refusal, DateTime.Now);
        Assert.Contains(refusal!, message, StringComparison.Ordinal);
        Assert.Contains("Tried again at", message, StringComparison.Ordinal);
        Assert.NotEqual("Synced", app.Main.Sharing.DescribeSync(app.Main.Store.CurrentVaultId));
        var other = (await app.Account.Repository!.GetVaultsAsync()).Single(vault => vault.Name == "Work").Id;
        Assert.Equal("Synced, 3 need attention", app.Main.Sharing.DescribeSync(other)); // Each item once, though it is in two lists.
        await AssertStillHereAsync(app);

        var copy = app.Main.Snapshot.Find<Host>(host.Id)!;
        server.WriteFailure = isEditRefused ? server.WriteFailure : null;
        await app.Account.Repository!.SaveAsync(copy with { Label = "Edited in the account" });
        await app.Account.SyncAsync();
        server.WriteFailure = null;
        await app.Account.RetryMoveAsync();
        await AssertMovedAsync(app);
        Assert.Equal("Edited in the account", app.Main.Snapshot.Find<Host>(host.Id)!.Label);
    });

    [Fact]
    public void AnItemRefusedAtLaunchIsNotSentAgainUnasked() => Run(async (server, app) =>
    {
        await FillAsync(app);
        server.WriteFailure = FakeServer.Fail(413, ApiErrorCode.LimitExceeded);
        await app.SetUpAsync();
        await AccountBench.UntilAsync(() => app.Account.MoveProblem is not null);
        server.WriteFailure = null;
        await app.RelaunchAsync();
        await AccountBench.UntilAsync(() => app.Account.MoveProblem is not null);
        await app.Account.SyncAsync();
        await AssertStillHereAsync(app);
        await app.Account.RetryMoveAsync();
        await AssertMovedAsync(app);
    });

    [Fact]
    public void TagsThatWereRefusedAreNamedAndSentAgain() => Run(async (server, app) =>
    {
        await FillAsync(app);
        var local = (await app.Local.GetVaultsAsync()).Single(vault => vault.Kind == VaultKind.Personal).Id;
        await app.Local.AddTagAsync("this-pc", local);
        server.OnWrite = () => server.WriteFailure = server.Writes.Count >= 3 ? FakeServer.Fail(413, ApiErrorCode.LimitExceeded) : null;
        await app.SetUpAsync();
        await AccountBench.UntilAsync(() => app.Account.MoveProblem is not null);
        Assert.Equal(["Tags"], app.Account.MoveProblem!.Names);
        await AssertStillHereAsync(app);
        (server.OnWrite, server.WriteFailure) = (null, null);
        await app.Account.RetryMoveAsync();
        await AssertMovedAsync(app);
        Assert.Contains("this-pc", app.Main.Snapshot.Tags);
    });

    [Fact]
    public void WithoutAConnectionTheVaultsOfThisPcStayUntilEverythingArrived() => Run(async (server, app) =>
    {
        await FillAsync(app);
        server.OnWrite = () => app.Api.IsOffline = true; // After the first item.
        await app.SetUpAsync();
        await AccountBench.UntilAsync(() => app.Api.IsOffline);
        await app.RelaunchAsync();
        await AccountBench.UntilAsync(() => app.Screen == AccountScreen.None);
        await AssertStillHereAsync(app);
        Assert.Single(app.Main.Snapshot.Hosts); // Those of the account, not both.

        server.OnWrite = null;
        app.Api.IsOffline = false;
        await app.Account.SyncAsync();
        await AssertMovedAsync(app);
    });

    /// <summary>The account keeps one list of tags: that of this PC does not arrive as an item of its own.</summary>
    [Theory]
    [InlineData(0)]
    [InlineData(255)]
    public void TagsOfBothSidesDoNotHoldTheMoveUp(byte listId) => Run(async (_, app) =>
    {
        await app.SetUpAsync();
        var personal = app.Main.Store.CurrentVaultId;
        await app.Account.Repository!.AddTagAsync("account", personal);
        await app.Account.SyncAsync();
        await app.Account.SignOutAsync();

        var local = (await app.Local.GetVaultsAsync()).Single().Id;
        await app.Local.SaveAsync(new Host { VaultId = local, Address = "second.example.com" });
        await app.Local.SaveAsync(new UnknownItem
        {
            Id = ItemId.FromBytes(Enumerable.Repeat(listId, ItemId.ByteCount).ToArray()),
            VaultId = local,
            Extras = JsonObject.Empty.With("kind", JsonValue.From(ItemKind.TagList)).With("tags", JsonValue.From(["this-pc"])),
        });
        await app.Local.AddTagAsync("this-pc", local);
        await app.Account.SignInAsync();
        await app.Account.UseRecoveryKeyAsync(true);
        await app.Account.RecoverAsync(app.RecoveryKey);
        await AssertMovedAsync(app);
        Assert.Equal("1 item moved into your account.", app.Account.Notice);
        Assert.Equal(["account", "this-pc"], (await app.Account.Repository.GetSnapshotAsync(personal)).Tags.Order());
    });

    [Fact]
    public void SigningOutBeforeTheItemsWereSentLosesNothing() => Run(async (server, app) =>
    {
        var (_, _, host) = await FillAsync(app);
        server.WriteFailure = FakeServer.Fail(413, ApiErrorCode.LimitExceeded);
        var recoveryKey = await app.SetUpAsync();
        await AccountBench.UntilAsync(() => app.Account.MoveProblem is not null);
        await app.Account.SignOutAsync(); // The dialog is answered with "Sign out anyway".
        Assert.Equal(AccountScreen.Welcome, app.Screen);
        Assert.Null(app.Account.MoveProblem);
        await AssertStillHereAsync(app, isMoving: false);

        server.WriteFailure = null;
        await app.Account.SignInAsync();
        await app.Account.UseRecoveryKeyAsync(true);
        await app.Account.RecoverAsync(recoveryKey);
        await AssertMovedAsync(app);
        Assert.NotNull(app.Main.Snapshot.Find<Host>(host.Id));
        Assert.Single(await app.Account.Repository!.GetVaultsAsync(), vault => vault.Name == "Work");
    });

    /// <summary>The server has the item, but not as it is here: the copy of the edited one went with the account's vaults.</summary>
    [Fact]
    public void AnEditThatWasNotSentBeforeSigningOutGoesAgain() => Run(async (server, app) =>
    {
        var group = await EditAfterAFirstMoveAsync(server, app);
        await app.Account.SignOutAsync(); // The dialog is answered with "Sign out anyway".
        server.WriteFailure = null;
        await SignInAgainAsync(app);
        await AssertMovedAsync(app);
        Assert.Equal("Renamed here", app.Main.Snapshot.Find<HostGroup>(group.Id)!.Name);
    });

    [Fact]
    public void WhatArrivedDoesNotGoAgainOverALaterEditInTheAccount() => Run(async (server, app) =>
    {
        var (_, group, _) = await FillAsync(app);
        server.OnWrite = () => server.WriteFailure = server.Writes.Count >= 2 ? FakeServer.Fail(413, ApiErrorCode.LimitExceeded) : null;
        await app.SetUpAsync();
        await AccountBench.UntilAsync(() => app.Account.MoveProblem is not null);
        (server.OnWrite, server.WriteFailure) = (null, null);
        var copy = app.Main.Snapshot.Find<HostGroup>(group.Id)!;
        await app.Account.Repository!.SaveAsync(copy with { Name = "Renamed in the account" });
        await app.Account.SyncAsync();
        await AssertStillHereAsync(app);

        await app.Account.SignOutAsync();
        await SignInAgainAsync(app);
        await AssertMovedAsync(app);
        Assert.Equal("Renamed in the account", app.Main.Snapshot.Find<HostGroup>(group.Id)!.Name);
        Assert.Single(app.Main.Snapshot.Hosts);
    });

    [Fact]
    public void AnEditThatWasRefusedAndDiscardedIsStillOnThisPc() => Run(async (server, app) =>
    {
        var group = await EditAfterAFirstMoveAsync(server, app);
        await app.Main.Sharing.ReadHeldAsync();
        await app.Main.Sharing.DiscardAsync(Assert.Single(app.Main.Sharing.Held));
        server.WriteFailure = null;
        await app.Account.SyncAsync();
        Assert.Contains("Renamed here", app.Account.MoveProblem!.Names);
        await AssertStillHereAsync(app);

        await app.Account.RetryMoveAsync();
        await AssertMovedAsync(app);
        Assert.Equal("Renamed here", app.Main.Snapshot.Find<HostGroup>(group.Id)!.Name);
    });

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void SigningOutSaysWhatIsLostAndWhatStays(bool movesLocal) => Run(async (server, app) =>
    {
        if (movesLocal)
        {
            await FillAsync(app);
        }

        server.WriteFailure = FakeServer.Fail(413, ApiErrorCode.LimitExceeded);
        await app.SetUpAsync();
        await (movesLocal ? AccountBench.UntilAsync(() => app.Account.MoveProblem is not null) : app.Main.CreateHostAsync("app.example.com"));
        app.Dialogs.Answer = DialogChoice.Cancel;
        await app.Account.SignOutAsync();
        var asked = app.Dialogs.Asked.Last();
        Assert.Contains("what has not synced is lost", asked.Message, StringComparison.Ordinal);
        Assert.Equal(movesLocal, asked.Message.Contains("What was on this PC before you signed in stays here", StringComparison.Ordinal));
    });

    [Fact]
    public void AMoveThatRunsWhileTheAppClosesDeletesAndReportsNothing() => Run(async (server, app) =>
    {
        await FillAsync(app);
        server.WriteFailure = FakeServer.Fail(413, ApiErrorCode.LimitExceeded);
        await app.SetUpAsync();
        await AccountBench.UntilAsync(() => app.Account.MoveProblem is not null);
        var problem = app.Account.MoveProblem;
        server.WriteFailure = null;
        var move = app.Account.RetryMoveAsync();
        await app.Account.DisposeAsync();
        await move;
        Assert.Equal(problem, app.Account.MoveProblem);
        await AssertStillHereAsync(app);
    });

    [Fact]
    public void AnotherAccountDoesNotGoOnWithTheMoveUnasked() => Run(async (server, app) =>
    {
        await FillAsync(app);
        server.WriteFailure = FakeServer.Fail(413, ApiErrorCode.LimitExceeded);
        await app.SetUpAsync();
        await AccountBench.UntilAsync(() => app.Account.MoveProblem is not null);
        await app.Account.SignOutAsync();

        server.WriteFailure = null;
        app.Api.Email = "bob@example.com";
        await app.SetUpAsync();
        await AccountBench.UntilAsync(() => app.Account.MoveProblem is not null);
        Assert.Equal(MoveQuestion.OfAnotherAccount, app.Account.MoveProblem!.Question);
        await app.Account.SyncAsync();
        Assert.Empty(app.Main.Snapshot.Items);
        await AssertStillHereAsync(app);

        await app.Account.RetryMoveAsync();
        await AssertMovedAsync(app);
        Assert.Single(app.Main.Snapshot.Hosts);
    });

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void AVaultThatIsSharedSinceItWasMadeIsAskedAbout(bool isThere) => Run(async (server, app) =>
    {
        await FillAsync(app);
        var local = (await app.Local.GetVaultsAsync()).Single(vault => vault.Name == "Work").Id;
        await app.Local.SaveAsync(new Host { VaultId = local, Address = "work.example.com" });
        server.WriteFailure = FakeServer.Fail(413, ApiErrorCode.LimitExceeded);
        await app.SetUpAsync();
        await AccountBench.UntilAsync(() => app.Account.MoveProblem?.Names.Count == 4);
        var repository = app.Account.Repository!;
        var work = (await repository.GetVaultsAsync()).Single(vault => vault.Name == "Work").Id;
        ObjectId team;
        lock (server.Gate)
        {
            team = server.CreateTeam("Ops");
        }

        await repository.AddAccessAsync(work, ApiPrincipalType.Team, team, ApiRole.Viewer);
        server.WriteFailure = null;
        await app.Account.RetryMoveAsync();
        Assert.Equal(new MoveProblem(["Work"], Question: MoveQuestion.VaultChanged), app.Account.MoveProblem);
        await app.Account.SyncAsync();
        Assert.Empty(server.VaultOf(work).Items);

        await app.Account.RetryMoveAsync(isThere);
        await AssertMovedAsync(app);
        Assert.Equal(isThere, server.VaultOf(work).Items.Count > 0);
        Assert.Equal(isThere ? 1 : 2, (await repository.GetVaultsAsync()).Count(vault => vault.Name == "Work"));
    });

    [Fact]
    public void ASecondPcOpensTheAccountWithTheRecoveryKey() => Run(async (server, app) =>
    {
        var recoveryKey = await app.SetUpAsync();
        await using var second = new AccountBench(server);
        await second.Main.StartAsync();
        await second.Account.SignInAsync();
        Assert.Equal(AccountScreen.Pairing, second.Screen);
        await second.Account.UseRecoveryKeyAsync(true);
        Assert.Equal(AccountScreen.EnterRecoveryKey, second.Screen);
        await second.Account.RecoverAsync("not a key");
        Assert.Equal(AccountScreen.EnterRecoveryKey, second.Screen);
        Assert.NotNull(second.Account.Error);
        second.Account.PropertyChanged += (_, change) =>
        {
            if (change.PropertyName == nameof(AccountModel.IsReady) && second.Account.IsReady)
            {
                _ = second.Account.LoadDevicesAsync(); // As Settings does, while the recovery still runs.
            }
        };
        await second.Account.RecoverAsync($" {recoveryKey} ");
        await AccountBench.UntilAsync(() => second.Screen == AccountScreen.None);
        await AccountBench.UntilAsync(() => second.Account.Devices.Count == 2);
        Assert.Equal(app.Main.Store.CurrentVaultId, second.Main.Store.CurrentVaultId);
    });

    [Fact]
    public void ASecondPcIsApprovedByTheFirst() => Run(async (server, app) =>
    {
        await app.SetUpAsync();
        await using var second = new AccountBench(server);
        await second.Main.StartAsync();
        await second.Account.SignInAsync();
        second.Account.StartPairing();
        Assert.IsType<PairingState.Waiting>(second.Account.Pairing);
        await AccountBench.UntilAsync(() => server.GetOpenPairings(app.Api.Caller).Count > 0);

        await app.Account.CheckPairingRequestsAsync();
        Assert.Equal("Fixture PC", app.Account.Approval!.Request.DeviceName);
        app.Account.StartApproval();
        await AccountBench.UntilAsync(() => app.Account.Approval!.State is PairingState.Confirm && second.Account.Pairing is PairingState.ShowCode);
        Assert.Equal(((PairingState.Confirm)app.Account.Approval!.State).Code, ((PairingState.ShowCode)second.Account.Pairing!).Code);
        await app.Account.Approval.ApproveAsync();
        await AccountBench.UntilAsync(() => second.Screen == AccountScreen.None);
        await AccountBench.UntilAsync(() => app.Account.Approval!.State is PairingState.Approved);
        app.Account.CloseApproval();
        Assert.Null(app.Account.Approval);
        await AccountBench.UntilAsync(() => app.Account.Devices.Count == 2);
    });

    [Fact]
    public void SigningOutAsksBeforeLosingChanges() => Run(async (_, app) =>
    {
        await app.SetUpAsync();
        app.Api.IsOffline = true;
        await app.Main.CreateHostAsync("app.example.com");
        app.Dialogs.Answer = DialogChoice.Cancel;
        await app.Account.SignOutAsync();
        Assert.Equal("1 change has not synced. Sign out anyway?", app.Dialogs.Asked.Single().Title);
        Assert.Equal(AccountScreen.None, app.Screen);

        app.Dialogs.Answer = DialogChoice.Primary;
        app.Api.IsOffline = false;
        app.Main.ShowSection(VaultSection.Settings);
        await app.Account.SignOutAsync();
        Assert.Equal(AccountScreen.Welcome, app.Screen);
        Assert.Equal(VaultSection.Hosts, app.Main.Section);
        Assert.Empty(app.Main.Snapshot.Items);
        Assert.Null(app.Account.User);
    });

    [Fact]
    public void AnEndedSignInHidesTheVaultsAndTheSameMemberGoesOn() => Run(async (server, app) =>
    {
        await app.SetUpAsync();
        await app.Main.CreateHostAsync("app.example.com");
        await app.Account.SyncAsync();
        lock (server.Gate)
        {
            server.RevokeGrant(app.Account.User!.DeviceId!.Value);
        }

        await app.Account.SyncAsync(); // The next call is refused.
        await AccountBench.UntilAsync(() => app.Screen == AccountScreen.SignIn);
        Assert.Empty(app.Main.Snapshot.Items);
        Assert.Equal("alice@example.com", app.Account.User!.Email);
        await app.Account.SignInAsync();
        await AccountBench.UntilAsync(() => app.Screen == AccountScreen.None);
        Assert.Single(app.Main.Snapshot.Hosts);
    });

    [Fact]
    public void VaultsThatDoNotOpenStayUntilTheUserStartsOver() => Run(async (_, app) =>
    {
        app.LocalProblem = new LocalVaultException(LocalVaultError.KeyMissing);
        await app.Account.UseLocalOnlyAsync();
        Assert.Equal(AccountScreen.LocalProblem, app.Screen);
        app.Dialogs.Answer = DialogChoice.Cancel;
        await app.Account.StartOverAsync();
        Assert.Equal(AccountScreen.LocalProblem, app.Screen);
        app.Dialogs.Answer = DialogChoice.Primary;
        await app.Account.StartOverAsync();
        Assert.Equal(AccountScreen.None, app.Screen);
    });

    [Fact]
    public void TheShortcutsOfTheAppWaitBehindTheAccountScreens() => Run(async (_, app) =>
    {
        Assert.False(AppCommands.Run(app.Main, "ctrl+t"));
        Assert.Empty(app.Main.Tabs.Tabs);
        await app.Account.UseLocalOnlyAsync();
        Assert.True(AppCommands.Run(app.Main, "ctrl+t"));
    });

    [Fact]
    public void ANewRecoveryKeyIsShownOnceAndTheDevicesAreListed() => Run(async (_, app) =>
    {
        var first = await app.SetUpAsync();
        await app.Account.ChangeRecoveryKeyAsync();
        Assert.True(app.Dialogs.ShownKey!.IsConfirmed);
        Assert.NotEqual(first, app.Dialogs.ShownKey.RecoveryKey);
        await app.Account.LoadDevicesAsync();
        var device = Assert.Single(app.Account.Devices);
        Assert.True(device.Current);
        Assert.StartsWith("Windows", DeviceText.Describe(device, DateTimeOffset.Now), StringComparison.Ordinal);
        Assert.Equal("3 hours ago", DeviceText.Ago(TimeSpan.FromHours(3.5)));
        Assert.Equal("just now", DeviceText.Ago(TimeSpan.FromHours(-1)));
    });

    private static void Run(Func<FakeServer, AccountBench, Task> test) => UiThread.Run(async () =>
    {
        using var folder = new TemporaryFolder();
        var server = new FakeServer();
        await using var app = new AccountBench(server, folder: folder.Path);
        await app.Main.StartAsync();
        app.Main.Store.SaveDelay = TimeSpan.Zero;
        await test(server, app);
    });

    /// <summary>The key and the group arrive and the host does not; then the group is edited on this PC, and that version is refused.</summary>
    private static async Task<HostGroup> EditAfterAFirstMoveAsync(FakeServer server, AccountBench app)
    {
        var (_, group, _) = await FillAsync(app);
        server.OnWrite = () => server.WriteFailure = server.Writes.Count >= 2 ? FakeServer.Fail(413, ApiErrorCode.LimitExceeded) : null;
        await app.SetUpAsync();
        await AccountBench.UntilAsync(() => app.Account.MoveProblem is not null);
        Assert.Equal(["app.example.com"], app.Account.MoveProblem!.Names);
        server.OnWrite = null;
        await app.Account.SignOutAsync();

        await app.Local.SaveAsync(group with { Name = "Renamed here" });
        await SignInAgainAsync(app);
        await AccountBench.UntilAsync(() => app.Account.MoveProblem?.Names.Contains("Renamed here") == true);
        return group;
    }

    private static async Task SignInAgainAsync(AccountBench app)
    {
        await app.Account.SignInAsync();
        await app.Account.UseRecoveryKeyAsync(true);
        await app.Account.RecoverAsync(app.RecoveryKey);
    }

    private static async Task AssertStillHereAsync(AccountBench app, bool isMoving = true)
    {
        var personal = (await app.Local.GetVaultsAsync()).Single(vault => vault.Kind == VaultKind.Personal);
        Assert.Equal(3, (await app.Local.GetSnapshotAsync(personal.Id)).Items.Count);
        if (isMoving)
        {
            Assert.True(app.Account.MovesLocalItems);
        }
    }

    private static async Task AssertMovedAsync(AccountBench app)
    {
        await AccountBench.UntilAsync(() => !app.Account.MovesLocalItems);
        Assert.False(await LocalItems.HasAnyAsync(app.Local));

        // The screen follows the account a moment later.
        var there = await app.Account.Repository!.GetSnapshotAsync(app.Main.Snapshot.Vault.Id);
        await AccountBench.UntilAsync(() => there.Items.All(item => item.Value.Equals(app.Main.Snapshot.Items.GetValueOrDefault(item.Key))));
    }

    /// <summary>A key, a group and a host in the personal vault, and an empty vault "Work".</summary>
    private static async Task<(KeyItem Key, HostGroup Group, Host Host)> FillAsync(AccountBench app)
    {
        var personal = (await app.Local.GetVaultsAsync()).Single().Id;
        var key = new KeyItem { VaultId = personal, Label = "Fixture key", KeyType = "ssh-ed25519" };
        var group = new HostGroup { VaultId = personal, Name = "Servers", KeyId = key.Id };
        var host = new Host { VaultId = personal, Address = "app.example.com", ParentId = group.Id, KeyId = key.Id };
        foreach (var item in (VaultItem[])[key, group, host])
        {
            await app.Local.SaveAsync(item);
        }

        await app.Local.AddVaultAsync(new Vault(ObjectId.NewId(), "Work", VaultKind.Shared));
        return (key, group, host);
    }
}
