using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>People in a shared vault: grants, roles, removal, rotation (docs/api-sharing.md; docs/E2E-vaults.md §6, §9).</summary>
public class SharingTests
{
    [Fact]
    public async Task Two_members_read_and_write_the_same_vault()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        var host = await shared.SaveAsync(owner);
        await using var member = await shared.AddAsync("member");
        Assert.Equal(owner.UserId, shared.State.Member(member.UserId)!.Grant!.GranterId);
        Assert.Equal(VaultPhase.Synced, shared.PhaseOf(member));
        Assert.Equal((ApiRole.Editor, ApiMemberState.Active), (member.Repository.GetInfo(shared.Id)!.Me.Role, member.Repository.GetInfo(shared.Id)!.Me.State));

        await member.EditAsync(host, item => item with { Username = "member-edit" });
        await member.SyncAsync();
        await owner.SyncAsync();
        Assert.Equal("member-edit", (await owner.HostAsync(host))!.Username);

        // Both pinned the other's key on first use, and say so.
        Assert.Equal((ApiPinKind.Tofu, ApiPinKind.Tofu), (shared.PinBy(owner, member), shared.PinBy(member, owner)));
        var members = await owner.Repository.GetMembersAsync(shared.Id);
        Assert.Equal([MemberKeyStatus.Me, MemberKeyStatus.Unverified], members.Select(entry => entry.KeyStatus));
        Assert.Equal(member.UserId, Assert.Single(await owner.Repository.GetAccessAsync(shared.Id)).PrincipalId);
    }

    [Fact]
    public async Task A_viewer_cannot_write()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await using var viewer = await shared.AddAsync("viewer", ApiRole.Viewer);
        Assert.True(viewer.Repository.GetStatus(shared.Id)!.IsReadOnly);
        var refused = await Assert.ThrowsAsync<VaultRepositoryException>(() => viewer.Repository.SaveAsync(Harness.NewHost(shared.Vault)));
        Assert.Equal(VaultRepositoryError.ReadOnly, refused.Error);
    }

    [Fact]
    public async Task Changes_queued_before_a_downgrade_are_kept_for_the_user_to_decide()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        var host = await shared.SaveAsync(owner);
        await using var member = await shared.AddAsync("member");
        member.Api.IsOffline = true;
        await member.EditAsync(host, item => item with { Label = "Queued" });
        await owner.Repository.ChangeAccessAsync(shared.Id, ApiPrincipalType.User, member.UserId, ApiRole.Viewer);
        member.Api.IsOffline = false;
        await member.SyncAsync();
        var refused = Assert.Single(await member.Repository.GetOrphanedChangesAsync());
        Assert.False(refused.LostAccess);
        Assert.Equal("Queued", Assert.IsType<Host>(Assert.Single(refused.Items)).Label);

        var personal = await member.VaultAsync();
        await member.Repository.CopyOrphanedChangesAsync(shared.Id, personal.Id, [.. refused.Changes.Select(change => change.Id)]);
        Assert.Empty(await member.Repository.GetOrphanedChangesAsync());
        var copy = Assert.Single((await member.Repository.GetSnapshotAsync(personal.Id)).Hosts);
        Assert.Equal("Queued", copy.Label);
        Assert.NotEqual(host.Id, copy.Id);
        Assert.Equal("Original", (await member.HostAsync(host))!.Label);
        await owner.SyncAsync();
        Assert.Equal("Original", (await owner.HostAsync(host))!.Label);
    }

    [Fact]
    public async Task Removing_a_member_rotates_the_keys_and_their_old_key_opens_nothing_new()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        var host = await shared.SaveAsync(owner);
        await using var member = await shared.AddAsync("member");
        await using var stays = await shared.AddAsync("stays");
        member.Api.IsOffline = true;
        await member.EditAsync(host, item => item with { Label = "After the removal" });
        var oldGrant = shared.State.Member(member.UserId)!.Grant!;

        await owner.Repository.RemoveAccessAsync(shared.Id, ApiPrincipalType.User, member.UserId);
        Assert.Equal((2, false), (shared.State.KeyVersion, shared.State.RotationPending));
        Assert.All(shared.State.Items.Values, item => Assert.Equal(2, item.KeyVersion));
        Assert.Null(shared.PinBy(owner, member));
        var secret = await shared.SaveAsync(owner, "Secret");
        await stays.SyncAsync();
        Assert.NotNull(await stays.HostAsync(secret));
        Assert.NotNull(await stays.HostAsync(host));

        member.Api.IsOffline = false;
        await member.SyncAsync();
        Assert.DoesNotContain(await member.Repository.GetVaultsAsync(), vault => vault.Id == shared.Id);
        var kept = Assert.Single(await member.Repository.GetOrphanedChangesAsync());
        Assert.True(kept.LostAccess);
        Assert.Equal(ApiErrorCode.NotFound, await Harness.CodeOfAsync(() => member.Api.GetChangesAsync(shared.Id, 0)));

        using var oldKey = await member.Repository.RunWithKeys(keys => oldGrant.ToCrypto().Open(
            shared.Id, keys.IdentityKey, member.UserId,
            VaultTrustAnchor.GranterPin(
                Pin.Create(PinKind.Tofu, keys.AccountKey, shared.Id, owner.UserId, Base64Url.Decode(shared.Server.Users[owner.UserId].Bundle!.IdentityPublicKey)!),
                PinKind.Tofu, owner.UserId, keys.AccountKey)));
        var sealedItem = shared.State.Items[secret.Id.ToString()];
        foreach (var version in (long[])[1, 2])
        {
            Assert.Throws<VaultCryptoException>(() => ItemCodec.Open(Base64Url.Decode(sealedItem.Blob!)!, secret.Id, shared.Id, oldKey, version));
        }

        await member.Repository.DiscardOrphanedChangesAsync(shared.Id, [.. kept.Changes.Select(change => change.Id)]);
        Assert.Empty(await member.Repository.GetOrphanedChangesAsync());
        Assert.Null(member.Repository.GetStatus(shared.Id));
    }

    [Fact]
    public async Task Leaving_makes_the_owner_rotate()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await shared.SaveAsync(owner);
        await using var member = await shared.AddAsync("member");
        Assert.Equal(ApiErrorCode.OwnerCannotLeave, await Harness.CodeOfAsync(() => owner.Repository.LeaveAsync(shared.Id)));
        await member.Repository.LeaveAsync(shared.Id);
        Assert.DoesNotContain(await member.Repository.GetVaultsAsync(), vault => vault.Id == shared.Id);
        await owner.SyncAsync();
        Assert.Equal((2, false, 1), (shared.State.KeyVersion, shared.State.RotationPending, shared.State.Members.Count));
        Assert.False(owner.Repository.GetStatus(shared.Id)!.IsReadOnly);
    }

    [Fact]
    public async Task A_pending_member_sees_nothing_until_an_owner_is_online_and_may_decline()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        var host = await shared.SaveAsync(owner);
        await using var waits = await shared.AddWithoutGrantAsync("waits");
        await using var declines = await shared.AddWithoutGrantAsync("declines");
        Assert.Equal(VaultPhase.WaitingForAccess, shared.PhaseOf(waits));
        Assert.True(waits.Repository.GetStatus(shared.Id)!.IsReadOnly);
        Assert.Empty((await waits.Repository.GetSnapshotAsync(shared.Id)).Items);
        Assert.Equal(waits.UserId, Assert.Single(await waits.Repository.GetMembersAsync(shared.Id)).Member.UserId);
        await declines.Repository.LeaveAsync(shared.Id);
        Assert.False(shared.State.RotationPending);

        owner.Api.IsOffline = false;
        await owner.SyncAsync();
        await waits.SyncAsync();
        Assert.Equal(VaultPhase.Synced, shared.PhaseOf(waits));
        Assert.NotNull(await waits.HostAsync(host));
    }

    [Fact]
    public async Task Only_the_owner_makes_managers_and_only_managers_change_access()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await using var manager = await shared.AddAsync("manager", ApiRole.Manager);
        await using var editor = await shared.AddAsync("editor");
        await using var other = await shared.PersonAsync("other");
        Task Add(TestDevice by, ApiRole role) => by.Repository.AddAccessAsync(shared.Id, ApiPrincipalType.User, other.UserId, role);
        Assert.Equal(ApiErrorCode.OwnerOnly, await Harness.CodeOfAsync(() => Add(manager, ApiRole.Manager)));
        Assert.Equal(SyncError.NotManager, await Harness.ErrorOfAsync(() => Add(editor, ApiRole.Viewer)));
        Assert.Equal(SyncError.NotManager, await Harness.ErrorOfAsync(() => manager.Repository.DeleteVaultAsync(shared.Id)));
        await manager.Repository.RenameVaultAsync(shared.Id, "Renamed");
        await owner.SyncAsync();
        Assert.Contains(await owner.Repository.GetVaultsAsync(), vault => vault.Name == "Renamed");
        var personal = await owner.VaultAsync();
        Assert.Equal(
            ApiErrorCode.PersonalVault,
            await Harness.CodeOfAsync(() => owner.Repository.AddAccessAsync(personal.Id, ApiPrincipalType.User, other.UserId, ApiRole.Editor)));
        await owner.Repository.DeleteVaultAsync(shared.Id);
        await editor.SyncAsync();
        Assert.Single(await editor.Repository.GetVaultsAsync());
    }

    [Fact]
    public async Task Items_under_a_newer_key_wait_for_the_grant()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        var old = await shared.SaveAsync(owner);
        await using var member = await shared.AddAsync("member");
        shared.OnServer(server => server.WithholdGrant(shared.Id, member.UserId));
        await owner.Repository.RotateKeysAsync(shared.Id);
        await member.SyncAsync();
        Assert.Equal(VaultPhase.WaitingForKey, shared.PhaseOf(member));
        var recent = await shared.SaveAsync(owner, "Recent");
        await member.SyncAsync();
        Assert.True(member.Repository.GetStatus(shared.Id) is { ShowsStaleItems: true, IsReadOnly: true });
        Assert.NotNull(await member.HostAsync(old));
        Assert.Null(await member.HostAsync(recent));
        Assert.Equal(SyncError.WaitingForKey, await Harness.ErrorOfAsync(() => member.EditAsync(old, item => item with { Port = 1 })));

        shared.OnServer(server => server.ReleaseGrant(shared.Id, member.UserId));
        await member.SyncAsync();
        Assert.Equal(VaultPhase.Synced, shared.PhaseOf(member));
        Assert.NotNull(await member.HostAsync(recent));
        await member.EditAsync(old, item => item with { Port = 2200 });
        await member.SyncAsync();
        await owner.SyncAsync();
        Assert.Equal(2200, (await owner.HostAsync(old))!.Port);
    }

    [Fact]
    public async Task An_edit_from_before_a_rotation_is_sealed_again_under_the_new_key()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        var host = await shared.SaveAsync(owner);
        await using var member = await shared.AddAsync("member");
        member.Api.IsOffline = true;
        await member.EditAsync(host, item => item with { Port = 2200 });
        await owner.Repository.RotateKeysAsync(shared.Id);
        member.Api.IsOffline = false;
        await member.SyncAsync();
        Assert.Equal(0, member.Repository.GetStatus(shared.Id)!.PendingChanges);
        await owner.SyncAsync();
        Assert.Equal(2200, (await owner.HostAsync(host))!.Port);
        Assert.Equal(2, shared.State.Items[host.Id.ToString()].KeyVersion);
    }

    [Fact]
    public async Task An_older_grant_than_the_one_accepted_is_refused_and_a_good_one_repairs_it()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await using var member = await shared.AddAsync("member");
        var first = shared.State.Member(member.UserId)!.Grant!;
        await owner.Repository.RotateKeysAsync(shared.Id);
        await member.SyncAsync();
        Assert.Equal(VaultPhase.Synced, shared.PhaseOf(member));
        var good = shared.State.Member(member.UserId)!.Grant!;
        shared.OnServer(_ => shared.State.Member(member.UserId)!.Grant = first);
        await member.SyncAsync();
        Assert.Equal(VaultPhase.KeyRolledBack, shared.PhaseOf(member));
        Assert.True(member.Repository.GetStatus(shared.Id)!.IsReadOnly);
        shared.OnServer(_ => shared.State.Member(member.UserId)!.Grant = good);
        await member.SyncAsync();
        Assert.Equal(VaultPhase.Synced, shared.PhaseOf(member));
    }
}
