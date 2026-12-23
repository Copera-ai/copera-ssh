using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Sync;

namespace CoperaSSH.Desktop.Tests;

/// <summary>"Sign in to sync": the vaults of this PC may go only once the server has everything, and only this member gets them.</summary>
public sealed class LocalVaultMoveTests
{
    private static readonly MoveOutcome Waiting = new MoveOutcome.Waiting();

    [Fact]
    public async Task ItEndsOnceTheServerHasEverything()
    {
        var pc = await Pc.CreateAsync();
        var account = new FakeMoveAccount();
        var move = pc.MoveTo(account);
        Assert.Equal(Waiting, await move.AdvanceAsync());
        await account.SyncAsync();
        Assert.Equal(new MoveOutcome.Finished(3, 1), await move.AdvanceAsync());

        var shared = (await account.GetVaultsAsync()).Single(vault => vault.Kind == VaultKind.Shared);
        var copied = await account.GetSnapshotAsync(shared.Id);
        Assert.Equal("Team", shared.Name);
        Assert.Equal(["edge"], copied.Tags);
        Assert.Equal(pc.Member.ParentId, copied.Find<Host>(pc.Member.Id)!.ParentId);
        Assert.Equal(3, account.Writes);
    }

    [Fact]
    public async Task ARefusedItemIsLeftUntilItIsAccepted()
    {
        var pc = await Pc.CreateAsync();
        var account = new FakeMoveAccount { Refuses = [pc.Host.Id] };
        var move = pc.MoveTo(account);
        await move.AdvanceAsync();
        await account.SyncAsync();
        Assert.Equal(Stopped(["web-1"]), await move.AdvanceAsync());

        // Discarding the change does not make the item arrive, nor copy it by itself.
        await account.DiscardAsync();
        Assert.Equal(Stopped(["web-1"]), await move.AdvanceAsync());
        Assert.Equal(3, account.Writes);

        account.Refuses = [];
        Assert.Equal(Waiting, await move.RetryAsync());
        await account.SyncAsync();
        Assert.Equal(new MoveOutcome.Finished(3, 1), await move.AdvanceAsync());
    }

    [Fact]
    public async Task ARefusedItemIsSentAgain()
    {
        var pc = await Pc.CreateAsync();
        var account = new FakeMoveAccount { Refuses = [pc.Host.Id] };
        var move = pc.MoveTo(account);
        await move.AdvanceAsync();
        await account.SyncAsync();
        await move.AdvanceAsync();
        account.Refuses = [];
        Assert.Equal(Waiting, await move.RetryAsync());
        await account.SyncAsync();
        Assert.Equal(new MoveOutcome.Finished(3, 1), await move.AdvanceAsync());
        Assert.Equal(3, account.Writes);
    }

    [Fact]
    public async Task AnOfflineMoveGoesOnAfterARelaunch()
    {
        var pc = await Pc.CreateAsync();
        var account = new FakeMoveAccount { IsOffline = true };
        Assert.Equal(Waiting, await pc.MoveTo(account).AdvanceAsync());
        Assert.Equal(Waiting, await pc.MoveTo(account).AdvanceAsync());
        account.IsOffline = false;
        var move = pc.MoveTo(account);
        Assert.Equal(Waiting, await move.AdvanceAsync());
        await account.SyncAsync();
        Assert.Equal(new MoveOutcome.Finished(3, 1), await move.AdvanceAsync());
        Assert.Equal(3, account.Writes);
    }

    [Fact]
    public async Task ASignOutCopiesAgainWhatWasNotSent()
    {
        var pc = await Pc.CreateAsync();
        var account = new FakeMoveAccount();
        Assert.Equal(Waiting, await pc.MoveTo(account).AdvanceAsync());
        await account.ForgetUnsentAsync();
        pc.Journal.ForgetUnsent();

        var move = pc.MoveTo(account);
        Assert.Equal(Waiting, await move.AdvanceAsync());
        await account.SyncAsync();
        Assert.Equal(new MoveOutcome.Finished(3, 1), await move.AdvanceAsync());
        Assert.Equal("web-1", (await account.PersonalAsync()).Find<Host>(pc.Host.Id)!.Label);
        Assert.Equal(2, (await account.GetVaultsAsync()).Count);
    }

    [Fact]
    public async Task AnotherAccountGetsEverythingOnlyWhenItIsChosen()
    {
        var pc = await Pc.CreateAsync();
        var (first, second) = (new FakeMoveAccount(), new FakeMoveAccount());
        await pc.MoveTo(first).AdvanceAsync();
        var move = pc.MoveTo(second, ObjectId.NewId());
        Assert.Equal(Stopped([], MoveQuestion.OfAnotherAccount), await move.AdvanceAsync());
        Assert.Equal(0, second.Writes);
        Assert.Equal(pc.Owner, pc.Journal.Account); // The first account goes on where it was.

        Assert.Equal(Waiting, await move.MoveHereAsync());
        Assert.Equal(3, second.Writes);
        await second.SyncAsync();
        Assert.Equal(new MoveOutcome.Finished(3, 1), await move.AdvanceAsync());
    }

    [Fact]
    public async Task WhatHappensInTheAccountAfterTheArrivalStays()
    {
        var pc = await Pc.CreateAsync();
        var other = new Host { VaultId = pc.Personal, Address = "192.0.2.72", Label = "db-1" };
        await pc.Local.SaveAsync(other);
        var account = new FakeMoveAccount { Refuses = [pc.Member.Id] };
        await pc.MoveTo(account).AdvanceAsync();
        await account.SyncAsync();
        await pc.MoveTo(account).AdvanceAsync();

        await account.Shown.SaveAsync((await account.PersonalAsync()).Find<Host>(pc.Host.Id)! with { Label = "Renamed" });
        await account.Shown.RemoveAsync([other.Id], account.Personal.Id);
        account.Refuses = [];
        var move = pc.MoveTo(account);
        await move.RetryAsync();
        await account.SyncAsync();
        Assert.Equal(new MoveOutcome.Finished(4, 1), await move.AdvanceAsync());
        Assert.Equal("Renamed", Assert.Single((await account.PersonalAsync()).Hosts).Label);
    }

    [Fact]
    public async Task AVaultMadeWithoutAnAnswerIsNotMadeTwice()
    {
        var pc = await Pc.CreateAsync();
        var account = new FakeMoveAccount { LosesNextVault = true };
        Assert.Equal(
            new MoveOutcome.Stopped(new MoveProblem(["Team"], "Something went wrong. Try again.")), await pc.MoveTo(account).AdvanceAsync());
        var move = pc.MoveTo(account);
        await move.AdvanceAsync();
        await account.SyncAsync();
        Assert.Equal(new MoveOutcome.Finished(3, 1), await move.AdvanceAsync());
        Assert.Equal(["Personal", "Team"], (await account.GetVaultsAsync()).Select(vault => vault.Name));
    }

    /// <summary>The name of a vault does not tell whose it is.</summary>
    [Fact]
    public async Task AVaultOfSomeoneElseWithTheSameNameGetsNothing()
    {
        var pc = await Pc.CreateAsync();
        var account = new FakeMoveAccount { FailsNextVault = true };
        await pc.MoveTo(account).AdvanceAsync();
        var theirs = account.Receive("Team");

        var move = pc.MoveTo(account);
        await move.AdvanceAsync();
        await account.SyncAsync();
        Assert.Equal(new MoveOutcome.Finished(3, 1), await move.AdvanceAsync());
        Assert.Empty((await account.GetSnapshotAsync(theirs.Id)).Items);
        var made = (await account.GetVaultsAsync()).Single(vault => vault.Name == "Team" && vault.Id != theirs.Id);
        Assert.NotNull((await account.GetSnapshotAsync(made.Id)).Find<Host>(pc.Member.Id));
    }

    /// <summary>Owner of it, shared with nobody, never written to: anything less gets a vault of its own.</summary>
    [Theory]
    [InlineData(true, true)]
    [InlineData(false, false)]
    [InlineData(null, false)]
    public async Task InDoubtANewVaultIsMade(bool? isShared, bool isUntouched)
    {
        var pc = await Pc.CreateAsync();
        var account = new FakeMoveAccount { LosesNextVault = true };
        await pc.MoveTo(account).AdvanceAsync();
        var first = (await account.GetVaultsAsync()).Single(vault => vault.Name == "Team");
        account.IsMute = isShared is null;
        if (isShared is { } shared)
        {
            account.Set(first.Id, new VaultStanding(IsOwner: true, shared, isUntouched));
        }

        var move = pc.MoveTo(account);
        await move.AdvanceAsync();
        account.IsMute = false;
        await move.AdvanceAsync();
        await account.SyncAsync();
        Assert.Equal(new MoveOutcome.Finished(3, 1), await move.AdvanceAsync());
        Assert.Empty((await account.GetSnapshotAsync(first.Id)).Items);
        Assert.Equal(3, (await account.GetVaultsAsync()).Count);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task AVaultThatIsSharedSinceGetsNothingUntilThePersonChooses(bool isNew)
    {
        var pc = await Pc.CreateAsync();
        var account = new FakeMoveAccount();
        var team = account.Receive("Team");
        pc.Journal.Begin(pc.Owner);
        pc.Journal.Set(pc.Team, new MoveJournal.Entry { Target = team.Id });
        var move = pc.MoveTo(account);
        for (var round = 0; round < 2; round++)
        {
            Assert.Equal(Stopped(["Team"], MoveQuestion.VaultChanged), await move.AdvanceAsync());
            Assert.Equal(Stopped(["Team"], MoveQuestion.VaultChanged), await move.RetryAsync());
            await account.SyncAsync();
        }

        var untouched = await account.GetSnapshotAsync(team.Id);
        Assert.Empty(untouched.Items);
        Assert.Empty(untouched.Tags);

        await (isNew ? move.UseNewVaultsAsync() : move.ContinueThereAsync());
        await account.SyncAsync();
        Assert.Equal(new MoveOutcome.Finished(3, 1), await move.AdvanceAsync());
        Assert.Equal(isNew, (await account.GetSnapshotAsync(team.Id)).Items.IsEmpty);
        Assert.Equal(isNew ? 3 : 2, (await account.GetVaultsAsync()).Count);
    }

    [Fact]
    public async Task AVaultThatCannotBeCheckedGetsNothing()
    {
        var pc = await Pc.CreateAsync();
        var account = new FakeMoveAccount { IsMute = true };
        var move = pc.MoveTo(account);
        var problem = Assert.IsType<MoveOutcome.Stopped>(await move.AdvanceAsync()).Problem;
        Assert.Equal(["Team"], problem.Names);
        Assert.NotNull(problem.Reason);
        Assert.Null(problem.Question);
        var made = (await account.GetVaultsAsync()).Single(vault => vault.Name == "Team");
        Assert.Empty((await account.GetSnapshotAsync(made.Id)).Items);
        account.IsMute = false;
        await move.AdvanceAsync();
        await account.SyncAsync();
        Assert.Equal(new MoveOutcome.Finished(3, 1), await move.AdvanceAsync());
    }

    [Fact]
    public async Task ATargetThatIsGoneStartsAgain()
    {
        var pc = await Pc.CreateAsync();
        var account = new FakeMoveAccount();
        var id = pc.Member.Id.ToString();
        pc.Journal.Begin(pc.Owner);
        pc.Journal.Set(pc.Team, new MoveJournal.Entry
        {
            Target = ObjectId.NewId(),
            Copied = { [id] = "1" },
            Arrived = { [id] = "1" },
        });
        var move = pc.MoveTo(account);
        await move.AdvanceAsync();
        await account.SyncAsync();
        Assert.Equal(new MoveOutcome.Finished(3, 1), await move.AdvanceAsync());
        var shared = (await account.GetVaultsAsync()).Single(vault => vault.Kind == VaultKind.Shared);
        Assert.NotNull((await account.GetSnapshotAsync(shared.Id)).Find<Host>(pc.Member.Id));
    }

    [Fact]
    public async Task ItsProgressIsReadBackAndAnUnreadableOneIsAsked()
    {
        using var folder = new TemporaryFolder();
        var path = Path.Combine(folder.Path, "move.json");
        var pc = await Pc.CreateAsync(new MoveJournal(path));
        var account = new FakeMoveAccount { Refuses = [pc.Host.Id] };
        await pc.MoveTo(account).AdvanceAsync();
        await account.SyncAsync();
        await pc.MoveTo(account).AdvanceAsync();
        pc = pc with { Journal = new MoveJournal(path) };
        Assert.Equal(Stopped(["web-1"]), await pc.MoveTo(account).AdvanceAsync());
        Assert.Equal(3, account.Writes);

        await File.WriteAllTextAsync(path, "{");
        pc = pc with { Journal = new MoveJournal(path) };
        Assert.Equal(Stopped([], MoveQuestion.OfUnknownAccount), await pc.MoveTo(account).AdvanceAsync());
        Assert.Equal(3, account.Writes);

        // What an earlier version did not write is empty.
        await File.WriteAllTextAsync(
            path, $$"""{"Account":"{{pc.Owner}}","Vaults":{"{{pc.Personal}}":{"Target":"{{account.Personal.Id}}"} } }""");
        Assert.Empty(new MoveJournal(path).Find(pc.Personal)!.Copied);
    }

    [Fact]
    public async Task VersionsChangeWithTheContentOnly()
    {
        using var folder = new TemporaryFolder();
        using var keys = new InMemoryLocalVaultKeyStore();
        var host = new Host { VaultId = ObjectId.NewId(), Address = "192.0.2.70" };
        string before;
        using (var local = new StoredLocalVaults(folder.Path, keys))
        {
            host = host with { VaultId = (await local.GetVaultsAsync()).Single().Id };
            await local.SaveAsync(host);
            before = (await local.GetItemVersionsAsync(host.VaultId))[host.Id];
            await local.SaveAsync(host);
            Assert.Equal(before, (await local.GetItemVersionsAsync(host.VaultId))[host.Id]);
        }

        using var again = new StoredLocalVaults(folder.Path, keys);
        Assert.Equal(before, (await again.GetItemVersionsAsync(host.VaultId))[host.Id]);
        await again.SaveAsync(host with { Port = 2222 });
        Assert.NotEqual(before, (await again.GetItemVersionsAsync(host.VaultId))[host.Id]);
    }

    [Fact]
    public void TheProblemIsPutIntoWords()
    {
        var left = new MoveProblem(["a", "b", "c", "d"], "The vault is full.");
        Assert.Equal("4 items on this PC are not in your account yet", AccountText.MoveTitle(left));
        Assert.Equal("a, b, c and 1 more. The vault is full. Nothing is deleted from this PC until everything has arrived.", AccountText.MoveMessage(left));
        Assert.Equal(("Try again", null), (AccountText.MoveButton(left), AccountText.MoveAlternative(left)));
        var changed = new MoveProblem(["Team"], Question: MoveQuestion.VaultChanged);
        Assert.Equal("Team is shared or has a new owner", AccountText.MoveTitle(changed));
        Assert.Equal(("Use a new vault", "Continue there"), (AccountText.MoveButton(changed), AccountText.MoveAlternative(changed)));
        Assert.Equal(
            "2 items and 1 vault moved into your account. 1 had another version there and was kept as a copy.",
            AccountText.DescribeMoved(new MoveOutcome.Finished(2, 1, 1)));
    }

    private static MoveOutcome.Stopped Stopped(ValueList<string> names, MoveQuestion? question = null) =>
        new(new MoveProblem(names, Question: question));

    /// <summary>Personal with one host, and Team with a group, a host in it and the tag "edge".</summary>
    private sealed record Pc(MemoryLocalVaults Local, MoveJournal Journal, ObjectId Personal, Host Host, ObjectId Team, Host Member)
    {
        internal ObjectId Owner { get; } = ObjectId.NewId();

        internal static async Task<Pc> CreateAsync(MoveJournal? journal = null)
        {
            var local = MemoryLocalVaults.WithPersonal();
            var personal = (await local.GetVaultsAsync()).Single().Id;
            var host = new Host { VaultId = personal, Address = "192.0.2.70", Label = "web-1" };
            await local.SaveAsync(host);
            var team = new Vault(ObjectId.NewId(), "Team", VaultKind.Shared);
            await local.AddVaultAsync(team);
            var group = new HostGroup { VaultId = team.Id, Name = "Edge" };
            var member = new Host { VaultId = team.Id, Address = "192.0.2.71", ParentId = group.Id, Tags = ["edge"] };
            await local.SaveAsync(group);
            await local.SaveAsync(member);
            return new Pc(local, journal ?? new MoveJournal(null), personal, host, team.Id, member);
        }

        /// <summary>What every launch of the app makes.</summary>
        internal LocalVaultMove MoveTo(FakeMoveAccount account, ObjectId? member = null) => new(Local, account, member ?? Owner, Journal);
    }
}
