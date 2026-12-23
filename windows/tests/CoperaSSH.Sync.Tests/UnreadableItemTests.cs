using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>Items that do not open are kept, carried and left to a person (docs/E2E-vaults.md §8.4, §9.2).</summary>
public class UnreadableItemTests
{
    [Fact]
    public async Task An_item_that_does_not_open_never_delays_a_rotation()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        var host = await shared.SaveAsync(owner);
        await using var member = await shared.AddAsync("member");
        var (id, blob) = (ItemId.NewId(), Junk());
        await member.Api.PutItemAsync(shared.Id, id, new ApiPutItemRequest(0, 1, blob));
        await owner.SyncAsync();
        Assert.Equal((VaultPhase.Synced, 1), (shared.PhaseOf(owner), owner.Repository.GetStatus(shared.Id)!.UnreadableItems));

        await owner.Repository.RemoveAccessAsync(shared.Id, ApiPrincipalType.User, member.UserId);
        Assert.Equal((2, false), (shared.State.KeyVersion, shared.State.RotationPending));
        Assert.True(shared.State.Items[id.ToString()] is { KeyVersion: 2, Deleted: false } carried && carried.Blob == blob);
        Assert.Equal(VaultPhase.Synced, shared.PhaseOf(owner));
        Assert.NotNull(await owner.HostAsync(host));
        Assert.Equal(new UnreadableItem(id, null), Assert.Single(await owner.Repository.GetUnreadableItemsAsync(shared.Id)));

        await owner.Repository.RestoreUnreadableItemsAsync(shared.Id, [id]); // Nothing to restore: it stays.
        Assert.Equal(1, owner.Repository.GetStatus(shared.Id)!.UnreadableItems);
        await owner.Repository.DeleteUnreadableItemsAsync(shared.Id, [id]);
        await owner.SyncAsync();
        Assert.True(shared.State.Items[id.ToString()].Deleted);
        Assert.True(owner.Repository.GetStatus(shared.Id) is { UnreadableItems: 0, IsFullySynced: true });
    }

    [Fact]
    public async Task The_last_readable_version_survives_rotations_and_a_restart_and_can_be_restored()
    {
        using var directory = new TempDirectory();
        var server = new FakeServer();
        var (owner, _) = await Harness.AccountAsync(server, "owner@example.com", directory.Path);
        await using var a = owner;
        var shared = new SharedVault(server, owner, await owner.Repository.CreateSharedVaultAsync("Team"));
        var host = await shared.SaveAsync(owner);
        await using var member = await shared.AddAsync("member");
        await ReplaceWithJunkAsync(shared, member, host);
        await owner.SyncAsync();
        await owner.Repository.RotateKeysAsync(shared.Id);
        await owner.Repository.RotateKeysAsync(shared.Id);
        await owner.RelaunchAsync();
        await owner.SyncAsync();

        var item = Assert.Single(await owner.Repository.GetUnreadableItemsAsync(shared.Id));
        Assert.Equal((host.Id, "Original"), (item.Id, Assert.IsType<Host>(item.LastReadable).Label));
        Assert.Equal("Original", (await owner.HostAsync(host))!.Label);
        Assert.Empty(await member.Repository.GetOrphanedChangesAsync());

        await owner.Repository.RestoreUnreadableItemsAsync(shared.Id, [host.Id]);
        await owner.SyncAsync();
        await member.SyncAsync();
        Assert.Equal("Original", (await member.HostAsync(host))!.Label);
        Assert.Equal((0, 0), (owner.Repository.GetStatus(shared.Id)!.UnreadableItems, member.Repository.GetStatus(shared.Id)!.UnreadableItems));
    }

    [Fact]
    public async Task An_edit_replaces_a_version_that_does_not_open_only_when_the_person_says_so()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        var (waiting, later) = (await shared.SaveAsync(owner), await shared.SaveAsync(owner));
        await using var member = await shared.AddAsync("member");
        owner.Api.IsOffline = true;
        await owner.EditAsync(waiting, item => item with { Label = "Edited before" });
        await ReplaceWithJunkAsync(shared, member, waiting);
        await ReplaceWithJunkAsync(shared, member, later);
        owner.Api.IsOffline = false;
        await owner.SyncAsync();
        await owner.EditAsync(later, item => item with { Label = "Edited after" });
        await owner.SyncAsync();
        Assert.All((Host[])[waiting, later], host => Assert.Equal(2, shared.State.Items[host.Id.ToString()].Rev));
        var changes = Assert.Single(await owner.Repository.GetOrphanedChangesAsync()).Changes;
        Assert.Equal(2, changes.Count);
        Assert.All(changes, change => Assert.Equal((OrphanReason.Unreadable, true), (change.Reason, change.HasChangedSince)));

        await owner.Repository.SendOrphanedChangesAsync(shared.Id);
        Assert.Equal(2, owner.Repository.GetStatus(shared.Id)!.RefusedChanges);
        await owner.Repository.SendOrphanedChangesAsync(shared.Id, [.. changes.Select(change => change.Id)]);
        await owner.SyncAsync();
        await member.SyncAsync();
        Assert.Equal(("Edited before", "Edited after"), ((await member.HostAsync(waiting))!.Label, (await member.HostAsync(later))!.Label));
    }

    [Fact]
    public async Task A_rotation_seals_a_plaintext_this_app_cannot_read_as_it_is()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        var host = await shared.SaveAsync(owner);
        await using var member = await shared.AddAsync("member");
        var plaintext = Enumerable.Repeat((byte)0xFF, 64).ToArray(); // No valid length, and no padding.
        using (var key = await KeyAsync())
        {
            var blob = new ItemCipher(shared.Id, key).SealPadded(plaintext, host.Id).Blob;
            await owner.Api.PutItemAsync(shared.Id, host.Id, new ApiPutItemRequest(1, 1, Base64Url.Encode(blob)));
        }

        // The member decides to replace it, offline.
        await member.SyncAsync();
        member.Api.IsDeaf = true;
        await member.SyncAsync();
        member.Api.IsOffline = true;
        await member.EditAsync(host, item => item with { Label = "Mine" });
        var change = Assert.Single(Assert.Single(await member.Repository.GetOrphanedChangesAsync()).Changes);
        await member.Repository.SendOrphanedChangesAsync(shared.Id, [change.Id]);

        await owner.Repository.RotateKeysAsync(shared.Id);
        var stored = shared.State.Items[host.Id.ToString()];
        Assert.Equal(2, stored.KeyVersion);
        using (var key = await KeyAsync())
        using (var padded = new ItemCipher(shared.Id, key).OpenPadded(new SealedItem(host.Id, 2, Base64Url.Decode(stored.Blob!)!)))
        {
            Assert.Equal(plaintext, padded.Span.ToArray());
        }

        Assert.Equal("Original", (await owner.HostAsync(host))!.Label);
        Assert.Equal(1, owner.Repository.GetStatus(shared.Id)!.UnreadableItems);

        // Still the version that was decided about: no second question.
        member.Api.IsOffline = false;
        await member.SyncAsync();
        Assert.True(member.Repository.GetStatus(shared.Id)!.IsFullySynced);
        await owner.SyncAsync();
        Assert.Equal("Mine", (await owner.HostAsync(host))!.Label);

        Task<VaultKey> KeyAsync() => owner.Repository.RunWithKeys(keys => shared.State.Member(owner.UserId)!.Grant!.ToCrypto()
            .Open(shared.Id, keys.IdentityKey, owner.UserId, VaultTrustAnchor.SelfGranted));
    }

    [Fact]
    public async Task A_refused_rotation_reads_the_vault_again_from_the_start()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await shared.SaveAsync(owner);

        // An item the server did not show in its place.
        var id = ItemId.NewId();
        shared.OnServer(_ => shared.State.Items[id.ToString()] = new ApiItemEnvelope(
            id.ToString(), shared.Id, 1, 1, 1, Deleted: false, FakeServer.Date, Junk()));
        await owner.Repository.RotateKeysAsync(shared.Id);
        Assert.Equal((2, 2), (shared.State.KeyVersion, shared.State.Items[id.ToString()].KeyVersion));
    }

    private static async Task ReplaceWithJunkAsync(SharedVault shared, TestDevice by, Host host) => await by.Api.PutItemAsync(
        shared.Id, host.Id, new ApiPutItemRequest(shared.State.Items[host.Id.ToString()].Rev, shared.State.KeyVersion, Junk()));

    /// <summary>What the server takes for a sealed item.</summary>
    private static string Junk()
    {
        var blob = new byte[93];
        blob[0] = 1;
        return Base64Url.Encode(blob);
    }
}
