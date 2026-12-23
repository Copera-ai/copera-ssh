using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Sync;
using CoperaSSH.Sync.Tests;

namespace CoperaSSH.Desktop.Tests;

public sealed class SharingTests
{
    [Fact]
    public void AVaultIsMadeSharedAndTakenAwayAgain() => Run(async (server, alice, bob) =>
    {
        var team = server.CreateTeam("Platform", bob.Account.User!.UserId);
        await ShareAsync(alice, "Servers");
        var sharing = alice.Main.Sharing;
        Assert.Equal(VaultSection.Sharing, alice.Main.Section);
        Assert.True(sharing.IsOwner);
        Assert.Equal([ApiRole.Manager, ApiRole.Editor, ApiRole.Viewer], sharing.Roles);

        await sharing.StartAddingAsync();
        await sharing.AddAsync(sharing.Candidates.Single(candidate => candidate.Id == team));
        Assert.Null(sharing.Error);
        Assert.Equal("Editor", sharing.Candidates.Single(candidate => candidate.Id == team).Status);
        Assert.Equal("Owner", sharing.Candidates.Single(candidate => candidate.Id == alice.Account.User!.UserId).Status);
        Assert.Equal("Team · 1 person", SharingText.Describe(Assert.Single(sharing.Entries)));
        Assert.Contains("through Platform", SharingText.Describe(sharing.Members[1]), StringComparison.Ordinal);

        await ArriveAsync(bob, "Servers");
        bob.Main.ShowSection(VaultSection.Sharing);
        await AccountBench.UntilAsync(() => bob.Main.Sharing.IsLoaded);
        Assert.False(bob.Main.Sharing.CanManage);
        bob.Dialogs.Answer = DialogChoice.Primary;
        await bob.Main.Sharing.LeaveAsync();
        Assert.Contains("through Platform", bob.Main.Sharing.Error, StringComparison.Ordinal);

        await sharing.ChangeRoleAsync(sharing.Entries[0], ApiRole.Viewer);
        Assert.Equal(ApiRole.Viewer, sharing.Members[1].Member.Role);
        alice.Dialogs.Answer = DialogChoice.Primary;
        await sharing.RemoveAsync(sharing.Entries[0]);
        Assert.Empty(sharing.Entries);
        Assert.Single(sharing.Members);
        await AccountBench.UntilAsync(() => bob.Main.Store.Vaults.Count == 1);
        await AccountBench.UntilAsync(() => bob.Main.Section == VaultSection.Hosts);
    });

    [Fact]
    public void NothingChangesWithoutAYes() => Run(async (_, alice, bob) =>
    {
        await ShareAsync(alice, "Servers", bob);
        var sharing = alice.Main.Sharing;
        alice.Dialogs.Answer = DialogChoice.Cancel;
        await sharing.RemoveAsync(sharing.Entries[0]);
        await sharing.DeleteVaultAsync();
        await sharing.LeaveAsync();
        Assert.Single(sharing.Entries);
        Assert.Equal("Servers", sharing.VaultName);

        alice.Dialogs.Answer = DialogChoice.Primary;
        await sharing.LeaveAsync();
        Assert.Contains("Make someone else the owner", sharing.Error, StringComparison.Ordinal);
    });

    [Fact]
    public void TwoMembersCompareCodes() => Run(async (_, alice, bob) =>
    {
        await ShareAsync(alice, "Servers", bob);
        await ArriveAsync(bob, "Servers");
        var sharing = alice.Main.Sharing;
        await sharing.VerifyAsync(sharing.Members[1]);
        Assert.Null(sharing.Error);
        await AccountBench.UntilAsync(() => bob.Main.Sharing.Requests.Count == 1);
        bob.Main.Sharing.Open(bob.Main.Sharing.Requests[0]);
        await bob.Main.Sharing.Verification!.AcceptAsync();
        await AccountBench.UntilAsync(() => sharing.Verification!.State is VerificationState.ShowCode && bob.Main.Sharing.Verification!.State is VerificationState.ShowCode);
        Assert.Equal(sharing.Verification!.State, bob.Main.Sharing.Verification!.State);
        await sharing.Verification.ConfirmAsync();
        await bob.Main.Sharing.Verification.ConfirmAsync();
        await AccountBench.UntilAsync(() => sharing.Verification.State is VerificationState.Completed);
        await sharing.CloseVerificationAsync();
        await AccountBench.UntilAsync(() => sharing.Members[1].KeyStatus == MemberKeyStatus.Verified);
        await bob.Main.Sharing.CloseVerificationAsync();
        Assert.Empty(bob.Main.Sharing.Requests);
    });

    [Fact]
    public void ChangesThatCannotBeSavedWaitForADecision() => Run(async (_, alice, bob) =>
    {
        await ShareAsync(alice, "Servers", bob);
        await ArriveAsync(bob, "Servers");
        bob.Api.IsOffline = true;
        await bob.Main.CreateHostAsync("192.0.2.7");
        await bob.Main.SaveAsync();
        alice.Dialogs.Answer = DialogChoice.Primary;
        await alice.Main.Sharing.RemoveAsync(alice.Main.Sharing.Entries[0]);
        bob.Api.IsOffline = false;
        await bob.Account.SyncAsync();

        var sharing = bob.Main.Sharing;
        await AccountBench.UntilAsync(() => sharing.Held.Count == 1);
        Assert.True(sharing.NeedsAttention);
        Assert.StartsWith("You no longer have access to Servers. 1 change", SharingText.Explain(sharing.Held[0]), StringComparison.Ordinal);
        Assert.Equal("192.0.2.7", SharingText.TitleOf(sharing.Held[0].Changes[0].Item));

        var personal = Assert.Single(sharing.DestinationsFor(sharing.Held[0]));
        await sharing.CopyAsync(sharing.Held[0], personal);
        await AccountBench.UntilAsync(() => bob.Main.Snapshot.Vault.Id == personal.Id && bob.Main.Snapshot.Hosts.Count() == 1);
        bob.Dialogs.Answer = DialogChoice.Primary;
        if (sharing.Held.Count > 0)
        {
            await sharing.DiscardAsync(sharing.Held[0]);
        }

        Assert.False(sharing.NeedsAttention);
    });

    [Fact]
    public void AnOlderVersionIsRestoredForEveryoneOnlyAfterAYes() => Run(async (server, alice, _) =>
    {
        await ShareAsync(alice, "Servers");
        await alice.Main.CreateHostAsync("192.0.2.7");
        await alice.Main.SaveAsync();
        await alice.Account.SyncAsync();
        var vault = alice.Main.Snapshot.Vault.Id;
        var id = alice.Main.Snapshot.Hosts.Single().Id;
        var state = server.Vaults.Single(one => one.Id == vault);
        var blob = new byte[93]; // What the server takes for a sealed item.
        blob[0] = 1;
        await alice.Api.PutItemAsync(vault, id, new ApiPutItemRequest(state.Items[id.ToString()].Rev, state.KeyVersion, Base64Url.Encode(blob)));
        await alice.Account.SyncAsync();
        var sharing = alice.Main.Sharing;
        await AccountBench.UntilAsync(() => sharing.Unreadable.Count == 1);
        var (items, unreadable, sent) = (sharing.Unreadable[0], state.Items[id.ToString()], server.Writes.Count);

        alice.Dialogs.Answer = DialogChoice.Cancel;
        await sharing.RestoreAsync(items, items.Items.Single());
        await alice.Account.SyncAsync();
        var asked = alice.Dialogs.Asked[^1];
        Assert.Equal(("Restore the last readable version?", "Restore"), (asked.Title, asked.Action));
        Assert.Equal("“192.0.2.7” replaces the version in Servers that this PC can't read, for everyone in the vault. This cannot be undone.", asked.Message);
        Assert.True(asked.IsDestructive);
        Assert.Equal((unreadable, sent), (state.Items[id.ToString()], server.Writes.Count));
        Assert.Single(sharing.Unreadable);

        alice.Dialogs.Answer = DialogChoice.Primary;
        await sharing.RestoreAsync(items, items.Items.Single());
        await alice.Account.SyncAsync();
        await AccountBench.UntilAsync(() => sharing.Unreadable.Count == 0);
        Assert.Null(sharing.Error);
        Assert.NotEqual(unreadable.Blob, state.Items[id.ToString()].Blob);
        Assert.Equal("192.0.2.7", alice.Main.Snapshot.Find<Host>(id)!.Address);
    });

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void AChangeRefusedAfterTheListWasShownStaysInIt(bool copies) => Run(async (server, alice, _) =>
    {
        await ShareAsync(alice, "Servers");
        var sharing = alice.Main.Sharing;
        server.FailingVault = alice.Main.Snapshot.Vault.Id;
        server.WriteFailure = FakeServer.Fail(413, ApiErrorCode.LimitExceeded);
        await RefuseAsync("192.0.2.7", 1);
        var shown = sharing.Held[0];
        if (copies)
        {
            await RefuseAsync("192.0.2.8", 2);
            await sharing.CopyAsync(shown, alice.Main.OtherVaults[0]);
        }
        else
        {
            alice.Dialogs.Answer = DialogChoice.Primary;
            alice.Dialogs.WhileAsking = () => RefuseAsync("192.0.2.8", 2);
            await sharing.DiscardAsync(shown);
        }

        Assert.Null(sharing.Error);
        Assert.Equal("192.0.2.8", SharingText.TitleOf(Assert.Single(Assert.Single(sharing.Held).Changes).Item));

        async Task RefuseAsync(string address, int count)
        {
            await alice.Main.CreateHostAsync(address);
            await alice.Main.SaveAsync();
            await alice.Account.SyncAsync();
            await AccountBench.UntilAsync(() => sharing.Held is [{ Changes: var changes }] && changes.Count == count);
        }
    });

    [Fact]
    public void AfterOneOfTwoChangesOfAnItemWasSentTheAppSaysThatTheOtherIsStillThere() => Run(async (_, alice, bob) =>
    {
        await ShareAsync(alice, "Servers", bob);
        await ArriveAsync(bob, "Servers");
        var vaultId = bob.Main.Snapshot.Vault.Id;
        var host = new Host { VaultId = vaultId, Address = "192.0.2.7" };
        await bob.Account.Repository!.SaveAsync(host);
        await bob.Account.SyncAsync();
        foreach (var port in (int[])[2200, 2201])
        {
            bob.Api.IsOffline = true;
            await bob.Account.Repository.SaveAsync(host with { Port = port });
            alice.Dialogs.Answer = DialogChoice.Primary;
            await alice.Main.Sharing.RemoveAsync(alice.Main.Sharing.Entries[0]);
            bob.Api.IsOffline = false;
            await bob.Account.SyncAsync();
            await alice.Main.Sharing.AddAsync(alice.Main.Sharing.Candidates.Single(candidate => candidate.Id == bob.Account.User!.UserId));
            Assert.Null(alice.Main.Sharing.Error);
            await bob.Account.SyncAsync();
        }

        var sharing = bob.Main.Sharing;
        await AccountBench.UntilAsync(() => sharing.Held is [{ CanSend: true, Changes.Count: 2 }]);
        Assert.Contains("the others stay in this list", SharingText.Explain(sharing.Held[0]), StringComparison.Ordinal);
        await sharing.SendAsync(sharing.Held[0], []);
        Assert.Null(sharing.Error);
        Assert.Equal(2201, Assert.IsType<Host>(Assert.Single(Assert.Single(sharing.Held).Changes).Item).Port);
        Assert.Contains("still in the list", bob.Account.Notice, StringComparison.Ordinal);
    });

    [Fact]
    public void AMoveTheOtherVaultDoesNotTakeSaysWhereTheItemsAre() => Run(async (server, alice, _) =>
    {
        await ShareAsync(alice, "Servers");
        var shared = alice.Main.Snapshot.Vault;
        await alice.Main.SwitchVaultAsync(alice.Main.OtherVaults[0].Id);
        await alice.Main.CreateHostAsync("192.0.2.8");
        await alice.Main.SaveAsync();
        await alice.Account.SyncAsync();
        server.FailingVault = shared.Id;
        server.WriteFailure = FakeServer.Fail(413, ApiErrorCode.LimitExceeded);
        await alice.Main.TransferAsync(alice.Main.Snapshot.Hosts.Single().Id, shared, TransferMode.Move);
        await alice.Account.SyncAsync();
        await AccountBench.UntilAsync(() => alice.Main.Sharing.StoppedMove is not null);
        Assert.Equal($"Some items could not be moved to Servers. They are still in {alice.Main.Snapshot.Vault.Name}.", alice.Main.Sharing.StoppedMove);
        await AccountBench.UntilAsync(() => alice.Main.Snapshot.Hosts.Any());
    });

    [Fact]
    public void AVerificationThatCouldNotContinueStartsOverWithTheSamePerson() => Run(async (server, alice, bob) =>
    {
        await ShareAsync(alice, "Servers", bob);
        await ArriveAsync(bob, "Servers");
        var sharing = alice.Main.Sharing;
        await sharing.VerifyAsync(sharing.Members[1]);
        var failed = sharing.Verification!;
        lock (server.Gate)
        {
            server.Verifications[failed.Verification.Id] = server.Verifications[failed.Verification.Id] with { Status = ApiVerificationStatus.Completed };
        }

        await AccountBench.UntilAsync(() => failed.State is VerificationState.Failed);
        await alice.Main.SwitchVaultAsync(alice.Main.OtherVaults[0].Id); // Another vault is on screen by now.
        alice.Api.IsOffline = true;
        await sharing.StartOverAsync(failed);
        Assert.Same(failed, sharing.Verification);
        Assert.NotNull(sharing.Error);

        alice.Api.IsOffline = false;
        await sharing.StartOverAsync(failed);
        Assert.Null(sharing.Error);
        Assert.NotSame(failed, sharing.Verification);
        Assert.IsType<VerificationState.WaitingForOther>(sharing.Verification!.State);
        Assert.Equal(
            (failed.Verification.VaultId, failed.Verification.ResponderId),
            (sharing.Verification.Verification.VaultId, sharing.Verification.Verification.ResponderId));
        Assert.NotEqual(failed.Verification.Id, sharing.Verification.Verification.Id);
    });

    [Fact]
    public void MovingToASharedVaultSaysWhoWillSeeIt() => Run(async (_, alice, bob) =>
    {
        await ShareAsync(alice, "Servers", bob);
        var shared = alice.Main.Snapshot.Vault;
        await alice.Main.SwitchVaultAsync(alice.Main.OtherVaults[0].Id);
        await alice.Main.CreateHostAsync("192.0.2.8");
        alice.Dialogs.Answer = DialogChoice.Cancel;
        await alice.Main.TransferAsync(alice.Main.Snapshot.Hosts.Single().Id, shared, TransferMode.Move);
        Assert.Contains("1 person besides you", alice.Dialogs.Asked[^1].Message, StringComparison.Ordinal);
        Assert.Single(alice.Main.Snapshot.Hosts);
    });

    private static async Task ShareAsync(AccountBench owner, string name, AccountBench? with = null)
    {
        owner.Dialogs.Text = name;
        await owner.Main.Sharing.CreateVaultAsync();
        await AccountBench.UntilAsync(() => owner.Main.Sharing.IsLoaded);
        if (with is not null)
        {
            await owner.Main.Sharing.StartAddingAsync();
            await owner.Main.Sharing.AddAsync(owner.Main.Sharing.Candidates.Single(candidate => candidate.Id == with.Account.User!.UserId));
            Assert.Null(owner.Main.Sharing.Error);
        }
    }

    private static async Task ArriveAsync(AccountBench member, string name)
    {
        await AccountBench.UntilAsync(() => member.Main.Store.Vaults.Any(vault => vault.Name == name));
        var id = member.Main.Store.Vaults.Single(vault => vault.Name == name).Id;
        await AccountBench.UntilAsync(() => member.Account.StatusOf(id) is { IsReadOnly: false, IsFullySynced: true });
        await member.Main.SwitchVaultAsync(id);
    }

    private static void Run(Func<FakeServer, AccountBench, AccountBench, Task> test) => UiThread.Run(async () =>
    {
        var server = new FakeServer();
        await using var alice = new AccountBench(server);
        await using var bob = new AccountBench(server, "bob@example.com");
        await alice.Main.StartAsync();
        await bob.Main.StartAsync();
        await alice.SetUpAsync();
        await bob.SetUpAsync();
        await test(server, alice, bob);
    });
}
