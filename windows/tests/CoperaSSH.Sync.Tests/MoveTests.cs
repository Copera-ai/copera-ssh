using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>A move deletes the source only once the server has it at the destination (docs/E2E.md §10).</summary>
public class MoveTests
{
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task A_move_the_destination_refuses_leaves_the_source_and_says_so(bool restart)
    {
        using var directory = new TempDirectory();
        await using var story = await Story.CreateAsync(directory.Path);
        var (device, other, source, destination) = story;
        var host = await story.SaveAsync("Original");
        List<SyncNotification> notified = [];
        var ids = await story.MoveAsync(host);
        Assert.Null(await device.HostAsync(host)); // Shown as moved until the server answers.
        if (restart)
        {
            await device.RelaunchAsync();
        }

        device.Repository.Notified += (_, notification) =>
        {
            lock (notified)
            {
                notified.Add(notification);
            }
        };
        story.Refuse(destination);
        await story.GoOnlineAsync();

        Assert.False(story.IsDeleted(host));
        Assert.Equal("Original", (await device.HostAsync(host))!.Label);
        Assert.Equal("Original", (await other.HostAsync(host))!.Label);
        var refused = Assert.Single(await device.Repository.GetOrphanedChangesAsync());
        Assert.Equal((destination.Id, OrphanReason.LimitExceeded), (refused.Vault.Id, Assert.Single(refused.Changes).Reason));
        await Harness.UntilAsync(() =>
        {
            lock (notified)
            {
                return notified.Contains(new SyncNotification.MoveStopped(source.Id, destination.Id));
            }
        });

        // The move is over: sending the copy again deletes nothing.
        device.Server.WriteFailure = null;
        await device.Repository.SendOrphanedChangesAsync(destination.Id);
        await device.SyncAsync();
        await device.SyncAsync();
        Assert.False(story.IsDeleted(host));
        Assert.Equal("Original", (await device.HostAsync(host with { Id = ids[host.Id], VaultId = destination.Id }))!.Label);
    }

    [Fact]
    public async Task The_source_is_not_deleted_while_the_destination_has_not_answered_yes()
    {
        await using var story = await Story.CreateAsync();
        var (device, _, source, destination) = story;
        var host = await story.SaveAsync("Original");
        await story.MoveAsync(host);
        story.Refuse(destination);
        device.Server.WriteFailure = FakeServer.Fail(403, ApiErrorCode.Forbidden); // It waits: this may change.
        await story.GoOnlineAsync();
        Assert.False(story.IsDeleted(host));
        Assert.Equal(1, device.Repository.GetStatus(source.Id)!.PendingChanges);

        device.Server.WriteFailure = null;
        await device.SyncAsync();
        Assert.True(story.IsDeleted(host));
        Assert.Single(device.Server.VaultOf(destination.Id).Items);
        Assert.True(device.Repository.GetStatus(source.Id)!.IsFullySynced);
    }

    [Fact]
    public async Task One_refused_item_keeps_the_whole_move_at_the_source()
    {
        await using var story = await Story.CreateAsync();
        var (device, _, source, destination) = story;
        var group = new HostGroup { VaultId = source.Id, Name = "Group" };
        await device.Repository.SaveAsync(group);
        var hosts = new[] { await story.SaveAsync("One", group.Id), await story.SaveAsync("Two", group.Id) };
        await story.MoveAsync(group);
        device.Server.OnWrite = () => story.Refuse(destination); // After the first one.
        await story.GoOnlineAsync();

        Assert.Single(device.Server.VaultOf(destination.Id).Items);
        Assert.All((VaultItem[])[group, .. hosts], item => Assert.False(story.IsDeleted(item)));
        var snapshot = await device.Repository.GetSnapshotAsync(source.Id);
        Assert.Equal(2, snapshot.HostsBelow(group.Id).Count());
    }

    [Fact]
    public async Task An_edit_that_was_not_sent_before_a_refused_move_comes_back_on_the_newest_version()
    {
        await using var story = await Story.CreateAsync();
        var (device, other, _, destination) = story;
        var host = await story.SaveAsync("Original");
        device.Api.IsOffline = true;
        await device.EditAsync(host, item => item with { Label = "Mine" });
        await story.MoveAsync(host);
        await other.EditAsync(host, item => item with { Port = 2200 });
        await other.SyncAsync();
        story.Refuse(destination);
        await story.GoOnlineAsync();
        await device.SyncAsync();
        await other.SyncAsync();
        Assert.True(await other.HostAsync(host) is { Label: "Mine", Port: 2200 });
    }

    [Fact]
    public async Task An_item_the_server_never_had_comes_back_when_its_move_is_refused()
    {
        await using var story = await Story.CreateAsync();
        var (device, other, source, destination) = story;
        device.Api.IsOffline = true;
        var host = Harness.NewHost(source);
        await device.Repository.SaveAsync(host);
        await story.MoveAsync(host);
        story.Refuse(destination);
        await story.GoOnlineAsync();
        await device.SyncAsync();
        await other.SyncAsync();
        Assert.NotNull(await device.HostAsync(host));
        Assert.NotNull(await other.HostAsync(host));
    }

    [Fact]
    public async Task An_edit_waiting_since_before_the_move_does_not_send_the_delete_first()
    {
        await using var story = await Story.CreateAsync();
        var (device, _, source, destination) = story;
        var host = await story.SaveAsync("Original");
        device.Api.IsOffline = true;
        await device.EditAsync(host, item => item with { Label = "Mine" }); // The delete takes its place in the queue.
        var ids = await story.MoveAsync(host);
        await story.GoOnlineAsync();
        Assert.Equal([(destination.Id, false), (source.Id, true)], device.Server.Writes.TakeLast(2).Select(write => (write.VaultId, write.IsDelete)));
        Assert.Equal("Mine", (await device.HostAsync(host with { Id = ids[host.Id], VaultId = destination.Id }))!.Label);
        Assert.Equal(0, device.Repository.GetStatus(source.Id)!.PendingChanges);
    }

    [Fact]
    public async Task A_move_whose_answer_was_lost_goes_on()
    {
        await using var story = await Story.CreateAsync();
        var (device, _, source, _) = story;
        var host = await story.SaveAsync("Original");
        await story.MoveAsync(host);
        device.Api.LoseAnswerOf = "PutItemAsync";
        await story.GoOnlineAsync();
        await device.SyncAsync();
        Assert.True(story.IsDeleted(host));
        Assert.True(device.Repository.GetStatus(source.Id)!.IsFullySynced);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task An_item_moved_twice_ends_in_the_last_vault_that_takes_it(bool isRefused)
    {
        await using var story = await Story.CreateAsync();
        var (device, _, _, middle) = story;
        var last = await device.Repository.CreateSharedVaultAsync("Last");
        var host = await story.SaveAsync("Original");
        var first = await story.MoveAsync(host);
        var inMiddle = host with { Id = first[host.Id], VaultId = middle.Id };
        var second = await device.Repository.TransferAsync(new TransferRequest([inMiddle.Id], middle.Id, last.Id, TransferMode.Move));
        if (isRefused)
        {
            story.Refuse(last);
        }

        await story.GoOnlineAsync();
        await device.SyncAsync();
        Assert.True(story.IsDeleted(host));
        Assert.Equal(isRefused, await device.HostAsync(inMiddle) is not null);
        Assert.Equal(isRefused ? 1 : 0, device.Server.VaultOf(middle.Id).Items.Values.Count(item => !item.Deleted));
        Assert.Equal(isRefused ? 0 : 1, device.Server.VaultOf(last.Id).Items.Count);
        Assert.NotNull(await device.HostAsync(host with { Id = second[inMiddle.Id], VaultId = last.Id }));
    }

    [Fact]
    public async Task A_moved_item_deleted_before_it_was_sent_is_deleted_at_the_source()
    {
        await using var story = await Story.CreateAsync();
        var (device, _, source, destination) = story;
        var host = await story.SaveAsync("Original");
        var ids = await story.MoveAsync(host);
        await device.Repository.RemoveAsync([ids[host.Id]], destination.Id);
        await story.GoOnlineAsync();
        Assert.True(story.IsDeleted(host));
        Assert.True(device.Repository.GetStatus(source.Id)!.IsFullySynced);
    }

    [Fact]
    public async Task Losing_the_destination_before_the_move_was_sent_leaves_the_source()
    {
        await using var story = await Story.CreateAsync();
        var (device, _, _, destination) = story;
        var host = await story.SaveAsync("Original");
        await story.MoveAsync(host);
        lock (device.Server.Gate)
        {
            device.Server.Vaults.Remove(device.Server.VaultOf(destination.Id));
        }

        await story.GoOnlineAsync();
        await device.SyncAsync();
        Assert.False(story.IsDeleted(host));
        Assert.NotNull(await device.HostAsync(host));
        Assert.True(Assert.Single(await device.Repository.GetOrphanedChangesAsync()).LostAccess);
    }

    /// <summary>On purpose: the person moved the item and the server took it. A slow connection must not change the outcome.</summary>
    [Fact]
    public async Task A_move_the_server_took_is_done_even_if_the_destination_is_lost_before_the_source_is_deleted()
    {
        await using var story = await Story.CreateAsync();
        var (device, _, source, destination) = story;
        var host = await story.SaveAsync("Original");
        await story.MoveAsync(host);
        device.Api.AfterCall = _ =>
        {
            // Once the server has it: a call that began offline may end only now, and must not count.
            lock (device.Server.Gate)
            {
                device.Api.IsOffline |= device.Server.VaultOf(destination.Id).Items.Count > 0;
            }
        };
        await story.GoOnlineAsync();
        Assert.Single(device.Server.VaultOf(destination.Id).Items);
        Assert.False(story.IsDeleted(host));

        device.Api.AfterCall = null;
        lock (device.Server.Gate)
        {
            device.Server.Vaults.Remove(device.Server.VaultOf(destination.Id));
        }

        await story.GoOnlineAsync();
        await device.SyncAsync();
        Assert.Null(device.Repository.GetStatus(destination.Id));
        Assert.True(story.IsDeleted(host));
        Assert.True(device.Repository.GetStatus(source.Id)!.IsFullySynced);
        Assert.Empty(await device.Repository.GetOrphanedChangesAsync());
    }

    /// <summary>One user with two devices and two vaults. The first device moves while it is offline.</summary>
    private sealed record Story(TestDevice Device, TestDevice Other, Vault Source, Vault Destination) : IAsyncDisposable
    {
        internal static async Task<Story> CreateAsync(string? cacheDirectory = null)
        {
            var (device, other, source) = await Harness.TwoDevicesAsync(cacheDirectory);
            var destination = await device.Repository.CreateSharedVaultAsync("Destination");
            device.Api.IsDeaf = true;
            return new Story(device, other, source, destination);
        }

        internal bool IsDeleted(VaultItem item) => Device.Server.VaultOf(Source.Id).Items[item.Id.ToString()].Deleted;

        internal async Task<Host> SaveAsync(string label, ItemId? parent = null)
        {
            var host = Harness.NewHost(Source, label) with { ParentId = parent };
            await Device.Repository.SaveAsync(host);
            await Device.SyncAsync();
            await Other.SyncAsync();
            return host;
        }

        internal Task<IReadOnlyDictionary<ItemId, ItemId>> MoveAsync(VaultItem item)
        {
            Device.Api.IsOffline = true;
            return Device.Repository.TransferAsync(new TransferRequest([item.Id], Source.Id, Destination.Id, TransferMode.Move));
        }

        internal void Refuse(Vault vault) =>
            (Device.Server.FailingVault, Device.Server.WriteFailure) = (vault.Id, FakeServer.Fail(413, ApiErrorCode.LimitExceeded));

        internal async Task GoOnlineAsync()
        {
            Device.Api.IsOffline = false;
            await Device.SyncAsync();
            await Other.SyncAsync();
        }

        public async ValueTask DisposeAsync()
        {
            await Device.DisposeAsync();
            await Other.DisposeAsync();
        }
    }
}
