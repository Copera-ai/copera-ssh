using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>Whose key this device goes by (docs/E2E-vaults.md §7.5).</summary>
public class PinTests
{
    [Fact]
    public void A_verified_key_is_remembered_when_the_server_no_longer_returns_the_pin() => UiThread.Run(async () =>
    {
        await using var pair = await VerificationTests.Pair.CreateAsync();
        await pair.CompleteAsync();
        var (shared, owner, member) = pair;
        await using var other = await shared.PersonAsync("other");
        shared.OnServer(server =>
        {
            shared.State.Pins.Remove((owner.UserId, member.UserId));
            server.ReplaceIdentityKey(member.UserId, server.Users[other.UserId].Bundle!.IdentityPublicKey);
        });

        await owner.Repository.RotateKeysAsync(shared.Id);
        Assert.Equal((ApiMemberState.Pending, null), (shared.State.Member(member.UserId)!.State, shared.State.Member(member.UserId)!.Grant));
        Assert.Null(shared.PinBy(owner, member));
        Assert.Equal(MemberKeyStatus.KeyChanged, await shared.KeyStatusAsync(member, seenBy: owner));
    });

    [Fact]
    public void A_remembered_pin_keeps_its_kind_and_none_is_written() => UiThread.Run(async () =>
    {
        await using var pair = await VerificationTests.Pair.CreateAsync();
        await pair.CompleteAsync();
        var (shared, owner, member) = pair;
        shared.OnServer(_ => shared.State.Pins.Remove((owner.UserId, member.UserId)));
        await owner.Repository.RotateKeysAsync(shared.Id);
        Assert.Equal(ApiMemberState.Active, shared.State.Member(member.UserId)!.State);
        Assert.Equal(MemberKeyStatus.Verified, await shared.KeyStatusAsync(member, seenBy: owner));
        Assert.Null(shared.PinBy(owner, member));
    });

    [Fact]
    public async Task A_first_pin_is_remembered_whatever_the_server_returns_later()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await using var member = await shared.AddAsync("member");
        var stranger = Harness.StrangerKey();
        var pin = Base64Url.Encode(await owner.Repository.RunWithKeys(keys =>
            Pin.Create(PinKind.Tofu, keys.AccountKey, shared.Id, member.UserId, Base64Url.Decode(stranger)!)));
        shared.OnServer(server =>
        {
            shared.State.Pins[(owner.UserId, member.UserId)] = new ApiPin(ApiPinKind.Tofu, pin, FakeServer.Date);
            server.ReplaceIdentityKey(member.UserId, stranger);
        });
        await owner.Repository.RotateKeysAsync(shared.Id);
        Assert.Equal(ApiMemberState.Pending, shared.State.Member(member.UserId)!.State);
    }

    [Fact]
    public async Task A_member_added_back_is_trusted_with_the_same_key_only()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await using var member = await shared.AddAsync("member");
        await RemoveAsync();
        await AddAsync();
        Assert.Equal(ApiMemberState.Active, shared.State.Member(member.UserId)!.State);

        await RemoveAsync();
        shared.OnServer(server => server.ReplaceIdentityKey(member.UserId, Harness.StrangerKey()));
        await AddAsync();
        Assert.Equal(ApiMemberState.Pending, shared.State.Member(member.UserId)!.State);
        var listed = (await owner.Repository.GetMembersAsync(shared.Id)).Single(entry => entry.Member.UserId == member.UserId);
        Assert.Equal((MemberKeyStatus.KeyChanged, true), (listed.KeyStatus, listed.CanForgetKey));

        await owner.Repository.ForgetSecurityKeyAsync(shared.Id, member.UserId);
        await owner.SyncAsync();
        Assert.Equal(ApiMemberState.Active, shared.State.Member(member.UserId)!.State);
        Assert.Equal(MemberKeyStatus.Unverified, await shared.KeyStatusAsync(member, seenBy: owner));

        Task RemoveAsync() => owner.Repository.RemoveAccessAsync(shared.Id, ApiPrincipalType.User, member.UserId);
        Task AddAsync() => owner.Repository.AddAccessAsync(shared.Id, ApiPrincipalType.User, member.UserId, ApiRole.Editor);
    }

    [Fact]
    public async Task A_first_pin_does_not_replace_a_verified_one_stored_while_it_was_sent()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await using var member = await shared.AddAsync("member");
        owner.Api.IsDeaf = true;
        await owner.SyncAsync();
        shared.OnServer(_ => shared.State.Pins.Remove((owner.UserId, member.UserId)));
        await owner.Repository.ForgetSecurityKeyAsync(shared.Id, member.UserId);
        var key = Base64Url.Decode(shared.Server.Users[member.UserId].Bundle!.IdentityPublicKey)!;
        var verified = await owner.Repository.RunWithKeys(keys => Pin.Create(PinKind.Verified, keys.AccountKey, shared.Id, member.UserId, key));
        owner.Api.AfterCall = name =>
        {
            if (name == "PutPinAsync")
            {
                owner.Repository.RememberVerifiedPinAsync(shared.Id, member.UserId, verified).GetAwaiter().GetResult();
            }
        };
        await owner.Repository.RotateKeysAsync(shared.Id);
        Assert.Equal(ApiPinKind.Tofu, shared.PinBy(owner, member));
        shared.OnServer(_ => shared.State.Pins.Remove((owner.UserId, member.UserId)));
        Assert.Equal(MemberKeyStatus.Verified, await shared.KeyStatusAsync(member, seenBy: owner));
    }

    [Fact]
    public async Task What_opened_with_a_forgotten_key_still_opens_after_a_restart()
    {
        using var directory = new TempDirectory();
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        var host = await shared.SaveAsync(owner);
        var (member, _) = await Harness.AccountAsync(shared.Server, "member@example.com", directory.Path);
        await using var b = member;
        await owner.Repository.AddAccessAsync(shared.Id, ApiPrincipalType.User, member.UserId, ApiRole.Editor);
        await member.SyncAsync();
        member.Api.IsDeaf = true;
        member.Api.IsOffline = true;
        await member.Repository.ForgetSecurityKeyAsync(shared.Id, owner.UserId);
        await member.RelaunchAsync();
        Assert.NotNull(await member.HostAsync(host));
    }
}
