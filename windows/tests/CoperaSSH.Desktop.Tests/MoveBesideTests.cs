using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Desktop.Tests;

/// <summary>Moving into an account that has some of the items already, under the same ids: it keeps what it has.</summary>
public sealed class MoveBesideTests
{
    private static readonly MoveOutcome Waiting = new MoveOutcome.Waiting();

    private readonly FakeMoveAccount _account = new();
    private readonly ObjectId _source = ObjectId.NewId();
    private readonly ObjectId _member = ObjectId.NewId();
    private readonly MemoryLocalVaults _local;
    private readonly MoveJournal _journal = new(null);

    public MoveBesideTests() => _local = new MemoryLocalVaults(new Vault(_source, "Personal", VaultKind.Personal));

    public enum Loss
    {
        SignOut,
        AnotherMember,
        DeletedCache,
        Discard,
    }

    [Fact]
    public async Task AnotherVersionInTheAccountStaysAndThisOneIsAdded()
    {
        var host = new Host { VaultId = _source, Address = "192.0.2.80", Label = "web", Password = "here" };
        await AddAsync(host, there => there with { Password = "there" });
        var (outcome, personal) = await MoveAllAsync();
        Assert.Equal(new MoveOutcome.Finished(1, 0, 1), outcome);
        Assert.Equal("there", personal.Find<Host>(host.Id)!.Password);
        var copy = Assert.Single(personal.Hosts, one => one.Id != host.Id);
        Assert.Equal(("here", "web (from this PC)"), (copy.Password, copy.Label));
    }

    /// <summary>Deleted in the account: it comes back as an item of its own, which can be deleted again.</summary>
    [Fact]
    public async Task WhatWasDeletedInTheAccountIsAddedAgain()
    {
        var host = new Host { VaultId = _source, Address = "192.0.2.87" };
        await AddAsync(host);
        await _account.Shown.RemoveAsync([host.Id], _account.Personal.Id);
        var (outcome, personal) = await MoveAllAsync();
        Assert.Equal(new MoveOutcome.Finished(1, 0, 1), outcome);
        var copy = Assert.Single(personal.Hosts);
        Assert.NotEqual(host.Id, copy.Id);
        Assert.Equal("192.0.2.87 (from this PC)", copy.Label);
    }

    [Fact]
    public async Task AnItemWrittenBySomeoneElseMeanwhileStaysAsTheyWroteIt()
    {
        var host = new Host { VaultId = _source, Address = "192.0.2.88", Label = "here" };
        await _local.SaveAsync(host);
        var move = NewMove();
        Assert.Equal(Waiting, await move.MoveHereAsync());
        _account.Overtake(host with { VaultId = _account.Personal.Id, Label = "there" });
        await _account.SyncAsync();
        Assert.Equal(Waiting, await move.AdvanceAsync());
        await _account.SyncAsync();
        Assert.Equal(new MoveOutcome.Finished(1, 0, 1), await move.AdvanceAsync());
        Assert.Equal(["here (from this PC)", "there"], (await _account.PersonalAsync()).Hosts.Select(one => one.Label!).Order());
    }

    /// <summary>The server has the item as it was before the edit, and the edit never got there.</summary>
    [Theory]
    [InlineData(Loss.SignOut, false)]
    [InlineData(Loss.SignOut, true)]
    [InlineData(Loss.AnotherMember, false)]
    [InlineData(Loss.AnotherMember, true)]
    [InlineData(Loss.DeletedCache, false)]
    [InlineData(Loss.DeletedCache, true)]
    [InlineData(Loss.Discard, false)]
    [InlineData(Loss.Discard, true)]
    public async Task ALaterEditIsNotTakenForTheVersionBefore(Loss loss, bool isSeen)
    {
        var host = new Host { VaultId = _source, Address = "192.0.2.91", Label = "one" };
        var other = new Host { VaultId = _source, Address = "192.0.2.92" };
        await _local.SaveAsync(host);
        await _local.SaveAsync(other);
        _account.Refuses = [other.Id];
        await NewMove().MoveHereAsync();
        await _account.SyncAsync();
        await NewMove().AdvanceAsync();

        await _local.SaveAsync(host with { Label = "two" });
        _account.Refuses = [host.Id];
        await NewMove().RetryAsync();
        await _account.SyncAsync();
        if (isSeen)
        {
            await NewMove().AdvanceAsync();
        }

        await (loss == Loss.Discard ? _account.DiscardAsync() : _account.ForgetUnsentAsync());
        if (loss is Loss.SignOut or Loss.AnotherMember)
        {
            _journal.ForgetUnsent();
        }

        if (loss == Loss.AnotherMember)
        {
            var outcomeThere = await new LocalVaultMove(_local, new FakeMoveAccount(), ObjectId.NewId(), _journal).AdvanceAsync();
            Assert.Equal(MoveQuestion.OfAnotherAccount, Assert.IsType<MoveOutcome.Stopped>(outcomeThere).Problem.Question);
        }

        _account.Refuses = [];
        var move = NewMove();
        var outcome = await move.AdvanceAsync();
        for (var round = 0; round < 3 && outcome is not MoveOutcome.Finished; round++)
        {
            if (outcome is MoveOutcome.Stopped)
            {
                await move.RetryAsync();
            }

            await _account.SyncAsync();
            outcome = await move.AdvanceAsync();
        }

        Assert.Equal(new MoveOutcome.Finished(2, 0), outcome);
        Assert.Equal("two", (await _account.PersonalAsync()).Find<Host>(host.Id)!.Label);
    }

    /// <summary>Edited on this PC before the move ended: only what the move itself wrote may be replaced.</summary>
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task AnEditOnThisPcReplacesOnlyWhatTheMoveWrote(bool isChangedThere)
    {
        var host = new Host { VaultId = _source, Address = "192.0.2.89", Label = "one" };
        var other = new Host { VaultId = _source, Address = "192.0.2.90" };
        await _local.SaveAsync(host);
        await _local.SaveAsync(other);
        _account.Refuses = [other.Id];
        await NewMove().MoveHereAsync();
        await _account.SyncAsync();
        await NewMove().AdvanceAsync();
        if (isChangedThere)
        {
            await _account.Shown.SaveAsync((await _account.PersonalAsync()).Find<Host>(host.Id)! with { Username = "ops" });
        }

        await _local.SaveAsync(host with { Label = "two" });
        _account.Refuses = [];
        var move = NewMove();
        await move.RetryAsync();
        await _account.SyncAsync();
        Assert.Equal(new MoveOutcome.Finished(2, 0, isChangedThere ? 1 : 0), await move.AdvanceAsync());
        Assert.Equal(
            isChangedThere ? ["one", "two (from this PC)"] : ["two"],
            (await _account.PersonalAsync()).Hosts.Where(one => one.Id != other.Id).Select(one => one.Label!).Order());
    }

    [Fact]
    public async Task WhatIsTheSameIsNotSavedAgain()
    {
        await AddAsync(new Host { VaultId = _source, Address = "192.0.2.80", Label = "", Tags = ["edge"] });
        var writes = _account.Writes;
        var (outcome, personal) = await MoveAllAsync();
        Assert.Equal(new MoveOutcome.Finished(1, 0), outcome);
        Assert.Single(personal.Hosts);
        Assert.Equal(writes, _account.Writes);
    }

    /// <summary>The group and the key were changed in the account, one host is the same there and one is only here.</summary>
    [Fact]
    public async Task AHostGoesWithTheGroupAndTheKeyOfThisPc()
    {
        var key = new KeyItem { VaultId = _source, Label = "deploy", KeyType = "ssh-ed25519", PrivateKey = "here", PublicKey = "AAAA" };
        var group = new HostGroup { VaultId = _source, Name = "Edge", KeyId = key.Id };
        var inner = new HostGroup { VaultId = _source, Name = "Inner", ParentId = group.Id };
        var same = new Host { VaultId = _source, Address = "192.0.2.81", ParentId = group.Id };
        await AddAsync(key, there => there with { PrivateKey = "there" });
        await AddAsync(group, there => there with { Name = "Renamed" });
        await AddAsync(same);
        var added = new Host { VaultId = _source, Address = "192.0.2.82", KeyId = key.Id, ParentId = inner.Id };
        await _local.SaveAsync(inner);
        await _local.SaveAsync(added);

        var (outcome, personal) = await MoveAllAsync();
        Assert.Equal(new MoveOutcome.Finished(5, 0, 2), outcome);
        Assert.Equal("there", personal.Find<KeyItem>(key.Id)!.PrivateKey);
        Assert.Equal("Renamed", personal.Find<HostGroup>(group.Id)!.Name);
        Assert.Equal(2, personal.Hosts.Count());
        Assert.Equal(group.Id, personal.Find<Host>(same.Id)!.ParentId);
        var copy = Assert.Single(personal.Groups, one => one.Name == "Edge (from this PC)");
        Assert.Equal(copy.Id, personal.Find<HostGroup>(inner.Id)!.ParentId);
        var host = personal.Find<Host>(added.Id)!;
        Assert.Equal(inner.Id, host.ParentId);
        var ownKey = personal.Find<KeyItem>(host.KeyId)!;
        Assert.Equal(("here", "deploy (from this PC)"), (ownKey.PrivateKey, ownKey.Label));
        Assert.Equal(ownKey.Id, copy.KeyId);
    }

    [Fact]
    public async Task AHostKeyThatTheAccountReplacedOrRemovedIsNotTrustedAgain()
    {
        var replaced = new KnownHost { VaultId = _source, HostPattern = "192.0.2.83", KeyType = "ssh-ed25519", PublicKey = "OLD" };
        var removed = replaced with { Id = ItemId.NewId(), HostPattern = "192.0.2.84" };
        await AddAsync(replaced, there => there with { PublicKey = "NEW" });
        await AddAsync(removed);
        await _account.Shown.RemoveAsync([removed.Id], _account.Personal.Id);
        var (outcome, personal) = await MoveAllAsync();
        Assert.Equal(new MoveOutcome.Finished(2, 0), outcome);
        Assert.Equal("NEW", Assert.Single(personal.KnownHosts).PublicKey);
    }

    /// <summary>Until the vault was pulled nobody knows what is there.</summary>
    [Fact]
    public async Task NothingIsSavedBeforeTheVaultIsKnown()
    {
        await _local.SaveAsync(new Host { VaultId = _source, Address = "192.0.2.85", Tags = ["edge"] });
        await _local.AddTagAsync("unused", _source);
        _account.IsOffline = true;
        var move = NewMove();
        Assert.Equal(Waiting, await move.MoveHereAsync());
        Assert.Equal(0, _account.Writes);
        Assert.Empty((await _account.PersonalAsync()).Tags);
        _account.IsOffline = false;
        Assert.Equal(Waiting, await move.AdvanceAsync());
        await _account.SyncAsync();
        Assert.Equal(new MoveOutcome.Finished(1, 0), await move.AdvanceAsync());
        Assert.Equal(["edge", "unused"], (await _account.PersonalAsync()).Tags);
    }

    /// <summary>The app quits between the two passes: the copy is not made twice.</summary>
    [Fact]
    public async Task ACopyIsMadeOnce()
    {
        var host = new Host { VaultId = _source, Address = "192.0.2.86", Label = "here" };
        await AddAsync(host, there => there with { Label = "there" });
        await NewMove().MoveHereAsync();
        _journal.Update(_source, entry => entry.Copied.Clear());
        var move = NewMove();
        Assert.Equal(Waiting, await move.AdvanceAsync());
        await _account.SyncAsync();
        Assert.Equal(new MoveOutcome.Finished(1, 0, 1), await move.AdvanceAsync());
        Assert.Equal(2, (await _account.PersonalAsync()).Hosts.Count());
    }

    /// <summary>What every launch of the app makes.</summary>
    private LocalVaultMove NewMove() => new(_local, _account, _member, _journal);

    /// <summary>In both places as it is here; <paramref name="change"/> is what happened to it in the account.</summary>
    private async Task AddAsync<T>(T item, Func<T, T>? change = null)
        where T : VaultItem
    {
        await _local.SaveAsync(item);
        var there = (T)(item with { VaultId = _account.Personal.Id });
        await _account.SaveAsync(change is null ? there : change(there));
        await _account.SyncAsync();
    }

    private async Task<(MoveOutcome Outcome, VaultSnapshot Personal)> MoveAllAsync()
    {
        var move = NewMove();
        var outcome = await move.MoveHereAsync();
        await _account.SyncAsync();
        if (outcome is MoveOutcome.Waiting)
        {
            outcome = await move.AdvanceAsync();
        }

        return (outcome, await _account.PersonalAsync());
    }
}
