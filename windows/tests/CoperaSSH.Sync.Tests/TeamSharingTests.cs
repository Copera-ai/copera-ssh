using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>Teams, managers, changed keys, transfer and succession (docs/E2E-vaults.md §6.5–§9.5).</summary>
public class TeamSharingTests
{
    [Fact]
    public async Task Joining_a_team_gives_access_and_leaving_it_rotates()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        var host = await shared.SaveAsync(owner);
        var team = shared.Server.CreateTeam("Ops");
        await owner.Repository.AddAccessAsync(shared.Id, ApiPrincipalType.Team, team, ApiRole.Editor);
        Assert.Equal(0, Assert.Single(await owner.Repository.GetAccessAsync(shared.Id)).MemberCount);
        await using var member = await shared.PersonAsync("member");
        shared.OnServer(server => server.AddParticipant(team, member.UserId));

        // Nobody clicks: the owner's app hears that a grant is needed, and the member's that it arrived.
        await Harness.UntilAsync(() => shared.PhaseOf(member) == VaultPhase.Synced && member.HostAsync(host).Result is not null);
        var refused = await Assert.ThrowsAsync<ApiException>(() => member.Repository.LeaveAsync(shared.Id));
        Assert.Equal((ApiErrorCode.TeamMember, team), (refused.Code, Assert.Single(refused.TeamIds)));
        Assert.Equal(team, Assert.Single((await owner.Repository.GetMembersAsync(shared.Id))[1].Member.Sources).PrincipalId);

        shared.OnServer(server => server.RemoveParticipant(team, member.UserId));
        await Harness.UntilAsync(() => shared.State is { KeyVersion: 2, RotationPending: false } && shared.PhaseOf(member) is null);
    }

    [Fact]
    public async Task A_manager_grants_and_rotates_while_the_owner_is_away()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        var host = await shared.SaveAsync(owner);
        await using var manager = await shared.AddAsync("manager", ApiRole.Manager);
        owner.Api.IsOffline = true;
        await using var member = await shared.AddAsync("member", by: manager);
        Assert.Equal(manager.UserId, shared.State.Member(member.UserId)!.Grant!.GranterId);
        Assert.NotNull(await member.HostAsync(host));

        await manager.Repository.RotateKeysAsync(shared.Id);
        Assert.All(shared.State.Members, entry => Assert.Equal((2, manager.UserId), (entry.Grant!.KeyVersion, entry.Grant.GranterId)));
        owner.Api.IsOffline = false;
        await owner.SyncAsync();
        Assert.Equal(ApiPinKind.Tofu, shared.PinBy(owner, manager));
        await member.SyncAsync();
        var written = await shared.SaveAsync(member, "After");
        await owner.SyncAsync();
        Assert.NotNull(await owner.HostAsync(written));
    }

    [Theory]
    [InlineData(ApiRole.Editor)]
    [InlineData(ApiRole.Manager)]
    public async Task The_owner_rotates_without_a_member_whose_key_changed(ApiRole role)
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await shared.SaveAsync(owner);
        await using var member = await shared.AddAsync("member", role);
        shared.OnServer(server => server.ReplaceIdentityKey(member.UserId, Harness.StrangerKey()));
        Assert.Equal(MemberKeyStatus.KeyChanged, await shared.KeyStatusAsync(member, seenBy: owner));
        await owner.Repository.RotateKeysAsync(shared.Id);
        await owner.SyncAsync(); // Nor does it grant them again.
        Assert.Equal(2, shared.State.KeyVersion);
        Assert.True(shared.State.Member(member.UserId) is { State: ApiMemberState.Pending, Grant: null });
        Assert.Equal(ApiPinKind.Tofu, shared.PinBy(owner, member));
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task A_manager_never_parks_the_owner_or_another_manager(bool isOwnerKey)
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await using var manager = await shared.AddAsync("manager", ApiRole.Manager);
        await using var other = await shared.AddAsync("other", ApiRole.Manager);
        await manager.Repository.RotateKeysAsync(shared.Id); // Pins everyone.
        var changed = isOwnerKey ? owner : other;
        shared.OnServer(server => server.ReplaceIdentityKey(changed.UserId, Harness.StrangerKey()));
        var refused = await Assert.ThrowsAsync<SyncException>(() => manager.Repository.RotateKeysAsync(shared.Id));
        Assert.Equal((SyncError.SecurityKeyChanged, changed.UserId), (refused.Error, refused.UserId));
        Assert.Equal(2, shared.State.KeyVersion);
        Assert.Equal(VaultPhaseKind.Error, shared.PhaseOf(manager)!.Kind);
    }

    [Fact]
    public async Task A_grant_from_someone_whose_key_changed_is_not_opened()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await using var manager = await shared.AddAsync("manager", ApiRole.Manager);
        owner.Api.IsOffline = true;
        await using var member = await shared.AddAsync("member", by: manager);
        shared.OnServer(server => server.ReplaceIdentityKey(manager.UserId, Harness.StrangerKey()));
        await manager.Repository.RotateKeysAsync(shared.Id);
        await member.SyncAsync();
        Assert.Equal(VaultPhase.GranterKeyChanged(manager.UserId), shared.PhaseOf(member));
        Assert.True(member.Repository.GetStatus(shared.Id)!.IsReadOnly);
        Assert.Equal(MemberKeyStatus.KeyChanged, await shared.KeyStatusAsync(manager, seenBy: member));
    }

    [Fact]
    public async Task A_grant_from_someone_who_cannot_grant_is_not_opened()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await using var editor = await shared.AddAsync("editor");
        await using var member = await shared.AddWithoutGrantAsync("member");
        shared.OnServer(server =>
        {
            var entry = shared.State.Member(member.UserId)!;
            entry.State = ApiMemberState.Active;
            entry.Grant = shared.State.Member(editor.UserId)!.Grant! with { UserId = member.UserId, GranterId = editor.UserId };
        });
        await member.SyncAsync();
        Assert.Equal(VaultPhaseKind.Error, shared.PhaseOf(member)!.Kind);
        Assert.Null(shared.PinBy(member, editor));
    }

    [Fact]
    public async Task Ownership_moves_to_a_member_who_hears_about_it()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await using var member = await shared.AddAsync("member");
        var heard = new TaskCompletionSource<ObjectId?>();
        member.Repository.Notified += (_, notification) =>
        {
            if (notification is SyncNotification.OwnerChanged change)
            {
                heard.TrySetResult(change.OwnerId);
            }
        };
        Assert.Equal(ApiErrorCode.MemberState, await Harness.CodeOfAsync(() => owner.Repository.TransferOwnershipAsync(shared.Id, owner.UserId)));
        await owner.Repository.TransferOwnershipAsync(shared.Id, member.UserId);
        Assert.Equal((member.UserId, false), (shared.State.OwnerId, shared.State.RotationPending));
        Assert.Equal(ApiRole.Manager, owner.Repository.GetInfo(shared.Id)!.Me.Role);
        Assert.Equal(member.UserId, await heard.Task.WaitAsync(TimeSpan.FromSeconds(10)));
        await member.SyncAsync();
        Assert.Equal(ApiRole.Owner, member.Repository.GetInfo(shared.Id)!.Me.Role);
    }

    [Fact]
    public async Task When_the_owner_leaves_the_workspace_a_manager_takes_over_and_rotates()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        var host = await shared.SaveAsync(owner);
        await using var editor = await shared.AddAsync("editor");
        await using var manager = await shared.AddAsync("manager", ApiRole.Manager);
        shared.OnServer(server => server.RemoveFromWorkspace(owner.UserId));
        await manager.SyncAsync();
        Assert.Equal((manager.UserId, 2, false), (shared.State.OwnerId, shared.State.KeyVersion, shared.State.RotationPending));
        await editor.SyncAsync();
        Assert.Equal(VaultPhase.Synced, shared.PhaseOf(editor));
        Assert.NotNull(await editor.HostAsync(host));
    }

    [Fact]
    public async Task The_directory_comes_in_pages()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await using var anna = await shared.PersonAsync("anna");
        await using var bruno = await shared.PersonAsync("bruno");
        foreach (var name in (string[])["Alpha", "Beta", "Gamma"])
        {
            shared.Server.CreateTeam(name);
        }

        var first = await owner.Repository.FindPeopleAsync(query: null);
        var second = await owner.Repository.FindPeopleAsync(query: null, first.NextCursor);
        Assert.Equal(["anna", "bruno", "owner"], first.Items.Concat(second.Items).Select(person => person.Name));
        Assert.Null(second.NextCursor);
        Assert.Equal("bruno", Assert.Single((await owner.Repository.FindPeopleAsync("bru")).Items).Name);
        Assert.Equal(["Alpha", "Beta"], (await owner.Repository.FindTeamsAsync("a")).Items.Select(team => team.Name));
    }
}
