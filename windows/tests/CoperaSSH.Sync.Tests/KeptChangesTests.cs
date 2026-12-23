using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>Changes that wait for a person (docs/E2E-vaults.md §9.3), and what outlives a membership (§6.4).</summary>
public class KeptChangesTests
{
    [Fact]
    public async Task Changes_from_before_a_removal_wait_when_the_vault_comes_back()
    {
        using var directory = new TempDirectory();
        await using var story = await Story.CreateAsync(directory.Path);
        var (shared, owner, member, host) = story;
        await story.LoseAndRegainAsync(whileAway: item => item);
        await member.RelaunchAsync();
        await member.SyncAsync();

        Assert.Equal("Original", (await member.HostAsync(host))!.Label);
        var orphans = Assert.Single(await member.Repository.GetOrphanedChangesAsync());
        Assert.Equal((false, true), (orphans.LostAccess, orphans.CanSend));
        var change = Assert.Single(orphans.Changes);
        Assert.Equal((OrphanReason.EarlierAccess, false, false), (change.Reason, change.IsDelete, change.HasChangedSince));
        Assert.Equal("Offline work", Assert.IsType<Host>(change.Item).Label);
        var status = member.Repository.GetStatus(shared.Id)!;
        Assert.Equal((1, 1, false), (status.PendingChanges, status.RefusedChanges, status.IsFullySynced));
        await owner.SyncAsync();
        Assert.Equal("Original", (await owner.HostAsync(host))!.Label);

        await member.Repository.SendOrphanedChangesAsync(shared.Id);
        await member.SyncAsync();
        await owner.SyncAsync();
        Assert.Equal("Offline work", (await owner.HostAsync(host))!.Label);
        Assert.True(member.Repository.GetStatus(shared.Id)!.IsFullySynced);
    }

    [Fact]
    public async Task A_kept_change_replaces_a_newer_version_only_when_the_person_says_so()
    {
        await using var story = await Story.CreateAsync();
        var (shared, owner, member, host) = story;
        await story.LoseAndRegainAsync(whileAway: item => item with { Port = 2200 });
        var change = Assert.Single(Assert.Single(await member.Repository.GetOrphanedChangesAsync()).Changes);
        Assert.True(change.HasChangedSince);

        await member.Repository.SendOrphanedChangesAsync(shared.Id);
        Assert.Single(await member.Repository.GetOrphanedChangesAsync());
        await member.Repository.SendOrphanedChangesAsync(shared.Id, [change.Id]);
        await member.SyncAsync();
        Assert.Empty(await member.Repository.GetOrphanedChangesAsync());
        await owner.SyncAsync();
        Assert.True(await owner.HostAsync(host) is { Label: "Offline work", Port: 22 });
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task A_kept_new_item_asks_only_if_it_was_deleted_since(bool isDeletedSince)
    {
        await using var story = await Story.CreateAsync();
        var (shared, owner, member, _) = story;
        var added = Harness.NewHost(shared.Vault);
        await story.LoseAndRegainAsync(
            whileAway: item => item,
            whileOnline: async () =>
            {
                if (isDeletedSince)
                {
                    // The server takes it, and the answer is lost: here it stays a new item.
                    member.Api.LoseAnswerOf = nameof(ISyncApi.PutItemAsync);
                    await member.Repository.SaveAsync(added);
                    await Harness.UntilAsync(() => member.Api.LoseAnswerOf is null);
                }
            },
            beforeReturn: async () =>
            {
                await owner.SyncAsync();
                Assert.Equal(isDeletedSince, await owner.HostAsync(added) is not null);
                if (isDeletedSince)
                {
                    await owner.Repository.RemoveAsync([added.Id], shared.Id);
                    await owner.SyncAsync();
                }
            },
            whileOffline: () => isDeletedSince ? Task.CompletedTask : member.Repository.SaveAsync(added));
        var change = Assert.Single(await member.Repository.GetOrphanedChangesAsync()).Changes.Single(change => change.Item?.Id == added.Id);
        Assert.Equal(isDeletedSince, change.HasChangedSince);

        await member.Repository.SendOrphanedChangesAsync(shared.Id);
        await member.SyncAsync();
        await owner.SyncAsync();
        Assert.Equal(!isDeletedSince, await owner.HostAsync(added) is not null);
        await member.Repository.SendOrphanedChangesAsync(shared.Id, [change.Id]);
        await member.SyncAsync();
        await owner.SyncAsync();
        Assert.NotNull(await owner.HostAsync(added));
    }

    [Fact]
    public async Task An_edit_after_the_return_does_not_replace_a_kept_change()
    {
        await using var story = await Story.CreateAsync();
        var (shared, _, member, host) = story;
        await story.LoseAndRegainAsync(whileAway: item => item);
        await member.EditAsync(host, item => item with { Port = 2200 });
        await member.SyncAsync();
        var change = Assert.Single(Assert.Single(await member.Repository.GetOrphanedChangesAsync()).Changes);
        Assert.Equal(("Offline work", true), (Assert.IsType<Host>(change.Item).Label, change.HasChangedSince));
        await member.Repository.DiscardOrphanedChangesAsync(shared.Id, [change.Id]);
        Assert.Empty(await member.Repository.GetOrphanedChangesAsync());
        Assert.True(await member.HostAsync(host) is { Label: "Original", Port: 2200 });
    }

    [Fact]
    public async Task A_vault_that_comes_back_is_held_to_the_key_version_it_had()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await using var member = await shared.AddAsync("member");
        var first = shared.State.Member(member.UserId)!.Grant!;
        await owner.Repository.RotateKeysAsync(shared.Id);
        await member.SyncAsync();
        var (vault, good) = (shared.State, shared.State.Member(member.UserId)!.Grant!);
        owner.Api.IsOffline = true;
        shared.OnServer(server => server.Vaults.Remove(vault));
        await member.SyncAsync();
        Assert.Null(shared.Server.Vaults.Find(entry => entry.Id == shared.Id));
        Assert.Null(member.Repository.GetStatus(shared.Id));

        shared.OnServer(server =>
        {
            server.Vaults.Add(vault);
            (vault.KeyVersion, vault.Member(member.UserId)!.Grant) = (1, first);
        });
        await member.SyncAsync();
        Assert.Equal(VaultPhase.KeyRolledBack, shared.PhaseOf(member));
        await Assert.ThrowsAsync<SyncException>(() => member.Repository.SaveAsync(Harness.NewHost(shared.Vault)));

        shared.OnServer(_ => (vault.KeyVersion, vault.Member(member.UserId)!.Grant) = (2, good));
        await member.SyncAsync();
        Assert.Equal(VaultPhase.Synced, shared.PhaseOf(member));
    }

    [Theory]
    [InlineData(ApiErrorCode.LimitExceeded, OrphanReason.LimitExceeded)]
    [InlineData(ApiErrorCode.ValidationError, OrphanReason.Invalid)]
    [InlineData(ApiErrorCode.PayloadTooLarge, OrphanReason.TooLarge)]
    public async Task A_refused_change_is_shown_with_its_reason_and_can_be_tried_again(ApiErrorCode code, OrphanReason reason)
    {
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        var host = await RefuseEditAsync(first, second, vault, code);
        var change = Assert.Single(Assert.Single(await first.Repository.GetOrphanedChangesAsync()).Changes);
        Assert.Equal((reason, "Mine"), (change.Reason, Assert.IsType<Host>(change.Item).Label));
        Assert.True(first.Repository.GetStatus(vault.Id) is { RefusedChanges: 1, IsFullySynced: false });

        // Later pulls go on moving it to the newest version.
        await second.EditAsync(host, item => item with { Port = 2200 });
        await second.SyncAsync();
        await first.SyncAsync();
        Assert.True(await first.HostAsync(host) is { Label: "Mine", Port: 2200 });
        await first.Repository.SendOrphanedChangesAsync(vault.Id);
        await first.SyncAsync();
        await second.SyncAsync();
        Assert.True(await second.HostAsync(host) is { Label: "Mine", Port: 2200 });
        Assert.True(first.Repository.GetStatus(vault.Id)!.IsFullySynced);
    }

    [Fact]
    public async Task A_refused_change_edited_again_is_sent_on_the_newest_version()
    {
        var (first, second, vault) = await Harness.TwoDevicesAsync();
        await using var a = first;
        await using var b = second;
        var host = await RefuseEditAsync(first, second, vault, ApiErrorCode.LimitExceeded);
        await second.EditAsync(host, item => item with { Port = 2200 });
        await second.SyncAsync();
        await first.SyncAsync();
        await first.EditAsync(host, item => item with { Label = "Mine again" });
        await first.SyncAsync();
        Assert.Equal(0, first.Repository.GetStatus(vault.Id)!.PendingChanges);
        await second.SyncAsync();
        Assert.True(await second.HostAsync(host) is { Label: "Mine again", Port: 2200 });
    }

    [Theory]
    [InlineData("retry")]
    [InlineData("edit")]
    [InlineData("replace")]
    [InlineData("theirs shrinks")]
    public async Task A_change_that_does_not_fit_with_a_newer_version_never_undoes_it_by_itself(string next)
    {
        using var directory = new TempDirectory();
        var (first, second, vault) = await Harness.TwoDevicesAsync(directory.Path);
        await using var a = first;
        await using var b = second;
        var (mine, theirs) = (new string('m', 40_000), new string('t', 40_000));
        var host = Harness.NewHost(vault);
        await first.Repository.SaveAsync(host);
        await first.SyncAsync();
        await second.SyncAsync();
        first.Api.IsOffline = true;
        await first.EditAsync(host, item => item with { Comment = mine });
        await second.EditAsync(host, item => item with { StartupCommand = theirs, Port = 2200 });
        await second.SyncAsync();
        first.Api.IsOffline = false;
        await first.SyncAsync();
        await first.RelaunchAsync();
        await first.SyncAsync();
        var change = Assert.Single(Assert.Single(await first.Repository.GetOrphanedChangesAsync()).Changes);
        Assert.Equal((OrphanReason.TooLarge, true), (change.Reason, change.HasChangedSince));

        switch (next)
        {
            case "retry":
                await first.Repository.SendOrphanedChangesAsync(vault.Id);
                break;
            case "edit":
                await first.EditAsync(host, item => item with { Comment = "Short" });
                Assert.True(await first.HostAsync(host) is { Comment: "Short", Port: 2200 });
                break;
            case "replace":
                await first.Repository.SendOrphanedChangesAsync(vault.Id, [change.Id]);
                break;
            default:
                await second.EditAsync(host, item => item with { StartupCommand = "ls" });
                await second.SyncAsync();
                break;
        }

        await first.SyncAsync();
        await second.SyncAsync();
        var current = (await second.HostAsync(host))!;
        Assert.Equal(
            next switch
            {
                "retry" => (null, theirs, 2200),
                "edit" => ("Short", theirs, 2200),
                "replace" => (mine, null, 22),
                _ => (mine, "ls", 2200),
            },
            (current.Comment, current.StartupCommand, current.Port ?? 0));
        Assert.Equal(next == "retry" ? 1 : 0, first.Repository.GetStatus(vault.Id)!.PendingChanges);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Of_two_kept_changes_of_one_item_the_second_waits_for_a_look_at_the_first(bool replace)
    {
        await using var story = await Story.CreateAsync();
        var (shared, owner, member, host) = story;
        await story.LoseAndRegainAsync(whileAway: item => item);
        await story.LoseAndRegainAsync(whileAway: item => item, edit: item => item with { Port = 2200 });
        var changes = Assert.Single(await member.Repository.GetOrphanedChangesAsync()).Changes;
        Assert.Equal([false, false], changes.Select(change => change.HasChangedSince));

        await member.Repository.SendOrphanedChangesAsync(shared.Id, replace ? [.. changes.Select(change => change.Id)] : null);
        await member.SyncAsync();
        await owner.SyncAsync();
        Assert.True(await owner.HostAsync(host) is { Label: "Offline work", Port: not 2200 });
        var left = Assert.Single(Assert.Single(await member.Repository.GetOrphanedChangesAsync()).Changes);
        Assert.Equal((true, 2200), (left.HasChangedSince, Assert.IsType<Host>(left.Item).Port));

        await member.Repository.SendOrphanedChangesAsync(shared.Id, [left.Id]);
        await member.SyncAsync();
        await owner.SyncAsync();
        Assert.Equal(2200, (await owner.HostAsync(host))!.Port);
        Assert.Empty(await member.Repository.GetOrphanedChangesAsync());
    }

    [Fact]
    public async Task A_kept_change_does_not_take_the_place_of_a_refused_one()
    {
        await using var story = await Story.CreateAsync();
        var (shared, _, member, host) = story;
        await story.LoseAndRegainAsync(whileAway: item => item);
        shared.Server.WriteFailure = FakeServer.Fail(413, ApiErrorCode.LimitExceeded);
        await member.EditAsync(host, item => item with { Port = 2200 });
        await member.SyncAsync();
        shared.Server.WriteFailure = null;
        var changes = Assert.Single(await member.Repository.GetOrphanedChangesAsync()).Changes;
        Assert.Equal(2, changes.Count);
        await member.Repository.SendOrphanedChangesAsync(shared.Id, [.. changes.Select(change => change.Id)]);
        await member.SyncAsync();
        var left = Assert.Single(Assert.Single(await member.Repository.GetOrphanedChangesAsync()).Changes);
        Assert.Equal(("Offline work", true), (Assert.IsType<Host>(left.Item).Label, left.HasChangedSince));
        Assert.Equal(2200, (await member.HostAsync(host))!.Port);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Trying_again_never_replaces_a_version_that_does_not_open_without_a_choice(bool refusedAgain)
    {
        await using var story = await Story.CreateAsync();
        var (shared, owner, member, host) = story;
        shared.Server.WriteFailure = FakeServer.Fail(413, ApiErrorCode.LimitExceeded);
        await member.EditAsync(host, item => item with { Label = "Mine" });
        await member.SyncAsync();
        shared.Server.WriteFailure = null;
        var junk = Base64Url.Encode([1, .. new byte[92]]);
        await owner.Api.PutItemAsync(
            shared.Id, host.Id, new ApiPutItemRequest(shared.State.Items[host.Id.ToString()].Rev, shared.State.KeyVersion, junk));
        await member.SyncAsync();
        var change = Assert.Single(Assert.Single(await member.Repository.GetOrphanedChangesAsync()).Changes);
        Assert.True(change.HasChangedSince);
        if (refusedAgain)
        {
            shared.Server.WriteFailure = FakeServer.Fail(413, ApiErrorCode.LimitExceeded);
            await member.Repository.SendOrphanedChangesAsync(shared.Id, [change.Id]);
            await member.SyncAsync();
            shared.Server.WriteFailure = null;
            Assert.True(Assert.Single(Assert.Single(await member.Repository.GetOrphanedChangesAsync()).Changes).HasChangedSince);
        }

        await member.Repository.SendOrphanedChangesAsync(shared.Id);
        await member.SyncAsync();
        Assert.Equal(junk, shared.State.Items[host.Id.ToString()].Blob);
    }

    [Fact]
    public async Task A_change_is_merged_and_sent_when_the_removal_was_never_seen()
    {
        await using var story = await Story.CreateAsync();
        var (shared, owner, member, host) = story;
        member.Api.IsDeaf = true;
        await member.SyncAsync();
        member.Api.IsOffline = true;
        await member.EditAsync(host, item => item with { Label = "Offline work" });
        await owner.Repository.RemoveAccessAsync(shared.Id, ApiPrincipalType.User, member.UserId);
        await owner.EditAsync(host, item => item with { Port = 2200 });
        await owner.Repository.AddAccessAsync(shared.Id, ApiPrincipalType.User, member.UserId, ApiRole.Editor);
        member.Api.IsOffline = false;
        await member.SyncAsync();
        await owner.SyncAsync();
        Assert.True(await owner.HostAsync(host) is { Label: "Offline work", Port: 2200 });
        Assert.Empty(await member.Repository.GetOrphanedChangesAsync());
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task A_kept_change_chosen_for_an_item_that_does_not_open_is_always_sent(bool isDelete)
    {
        await using var story = await Story.CreateAsync();
        var (shared, owner, member, host) = story;
        if (isDelete)
        {
            await story.LoseAndRegainAsync(whileAway: item => item, isDelete, beforeReturn: WriteJunkAsync); // Nothing is shown for it.
        }
        else
        {
            await story.LoseAndRegainAsync(whileAway: item => item with { Label = "Offline work" }); // The same is shown for it.
            await WriteJunkAsync();
            await member.SyncAsync();
        }

        var change = Assert.Single(Assert.Single(await member.Repository.GetOrphanedChangesAsync()).Changes);
        Assert.Equal((isDelete, true), (change.IsDelete, change.HasChangedSince));

        await member.Repository.SendOrphanedChangesAsync(shared.Id, [change.Id]);
        await member.SyncAsync();
        await owner.SyncAsync();
        Assert.Equal(isDelete, shared.State.Items[host.Id.ToString()].Deleted);
        Assert.Equal(isDelete ? null : "Offline work", (await owner.HostAsync(host))?.Label);
        Assert.True(member.Repository.GetStatus(shared.Id) is { UnreadableItems: 0, IsFullySynced: true });

        async Task WriteJunkAsync()
        {
            await owner.SyncAsync();
            await owner.Api.PutItemAsync(shared.Id, host.Id, new ApiPutItemRequest(
                shared.State.Items[host.Id.ToString()].Rev, shared.State.KeyVersion, Base64Url.Encode([1, .. new byte[92]])));
        }
    }

    private static async Task<Host> RefuseEditAsync(TestDevice first, TestDevice second, Vault vault, ApiErrorCode code)
    {
        var host = Harness.NewHost(vault);
        await first.Repository.SaveAsync(host);
        await first.SyncAsync();
        await second.SyncAsync();
        first.Server.WriteFailure = FakeServer.Fail(400, code);
        await first.EditAsync(host, item => item with { Label = "Mine" });
        await first.SyncAsync();
        first.Server.WriteFailure = null;
        return host;
    }

    /// <summary>A member with an unsent edit, whose access ends and begins again.</summary>
    private sealed record Story(SharedVault Shared, TestDevice Owner, TestDevice Member, Host Host) : IAsyncDisposable
    {
        internal static async Task<Story> CreateAsync(string? cacheDirectory = null)
        {
            var shared = await SharedVault.CreateAsync();
            var host = await shared.SaveAsync(shared.Owner);
            var (member, _) = await Harness.AccountAsync(shared.Server, "member@example.com", cacheDirectory);
            var story = new Story(shared, shared.Owner, member, host);
            await story.AddAsync();
            return story;
        }

        internal async Task LoseAndRegainAsync(
            Func<Host, Host> whileAway, bool isDelete = false, Func<Task>? beforeReturn = null, Func<Host, Host>? edit = null,
            Func<Task>? whileOnline = null, Func<Task>? whileOffline = null)
        {
            await (whileOnline?.Invoke() ?? Task.CompletedTask);
            Member.Api.IsOffline = true;
            await (isDelete
                ? Member.Repository.RemoveAsync([Host.Id], Shared.Id)
                : Member.EditAsync(Host, edit ?? (item => item with { Label = "Offline work" })));
            await (whileOffline?.Invoke() ?? Task.CompletedTask);
            await Owner.Repository.RemoveAccessAsync(Shared.Id, ApiPrincipalType.User, Member.UserId);
            Member.Api.IsOffline = false;
            await Member.SyncAsync();
            Assert.True(Assert.Single(await Member.Repository.GetOrphanedChangesAsync()).LostAccess);
            await Owner.EditAsync(Host, whileAway);
            await (beforeReturn?.Invoke() ?? Task.CompletedTask);
            await AddAsync();
        }

        public async ValueTask DisposeAsync()
        {
            await Owner.DisposeAsync();
            await Member.DisposeAsync();
        }

        private async Task AddAsync()
        {
            await Owner.Repository.AddAccessAsync(Shared.Id, ApiPrincipalType.User, Member.UserId, ApiRole.Editor);
            await Member.SyncAsync();
        }
    }
}
