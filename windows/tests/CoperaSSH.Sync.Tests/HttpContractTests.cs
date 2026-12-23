using System.Security.Cryptography;
using CoperaSSH.Api;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>Requests and answers against docs/api.md and docs/api-sharing.md.</summary>
public class HttpContractTests
{
    [Fact]
    public void The_routes_of_the_fixture_are_those_of_the_documents() => Assert.Equal(
        ApiDocuments.Routes.OrderBy(route => route.Key, StringComparer.Ordinal),
        Route.All.Select(route => KeyValuePair.Create(route.Name, route.IsProven)).OrderBy(route => route.Key, StringComparer.Ordinal));

    [Fact]
    public void The_shapes_of_the_fixture_are_those_of_the_documents()
    {
        // Two blocks say more than their own fields.
        Assert.Equal(["devicePublicKey", "deviceGrant"], ApiDocuments.Shapes["PutKeyBundle"]);
        var nested = Contract.Shapes["RotateItem"].Select(field => field.Name);
        Assert.Equal(NamesOf("RotateVault").Union(nested).Order(), ApiDocuments.Shapes["RotateVault"].Order());
        var others = ApiDocuments.Shapes.Where(shape => shape.Key is not ("PutKeyBundle" or "RotateVault")).ToList();
        Assert.True(others.Count >= 17, $"only {others.Count} shapes found");
        Assert.All(others, shape => Assert.Equal(shape.Value.Order(), NamesOf(shape.Key).Order()));
    }

    [Fact]
    public void Every_documented_error_code_is_known() => Assert.All(ApiDocuments.Errors.Keys, code =>
        Assert.True(Enum.TryParse<ApiErrorCode>(code.Replace("_", "", StringComparison.Ordinal), ignoreCase: true, out _), code));

    /// <summary>The server refuses, and reports, whatever does not have the documented shape.</summary>
    [Fact]
    public async Task Every_route_is_called_as_documented_and_its_answer_is_read()
    {
        await using var copera = await HttpCopera.StartAsync();
        var (first, second, _) = await HttpDevice.TwoDevicesAsync(copera);
        await using var a = first;
        await using var b = second;
        await using var member = await HttpDevice.SetUpAsync(copera, "member@example.com");
        var (api, proof) = (first.Api, first.Proof);

        await SharingAsync(copera, first, member);
        await VerificationAsync(first, member);
        await PairingAsync(copera, first);

        Assert.Equal("Fixture PC", (await api.GetDevicesAsync()).Single(device => device.Current).Name);
        Assert.Equal(first.UserId, (await api.GetIdentityAsync(first.UserId)).UserId);
        Assert.Equal(ApiErrorCode.NotFound, await Harness.CodeOfAsync(() => api.GetIdentityAsync(ObjectId.NewId())));
        Assert.Equal(2, (await api.GetDirectoryMembersAsync()).Items.Count);
        Assert.NotNull((await api.GetDirectoryMembersAsync(limit: 1)).NextCursor);
        Assert.Equal("member", Assert.Single((await api.GetDirectoryMembersAsync("MEMBER@example.com")).Items).Name);
        await first.Session.RotateRecoveryKeyAsync();
        Assert.Equal(ApiErrorCode.InvalidKeyProof, await Harness.CodeOfAsync(() => api.PutRecoveryWrapAsync(Sealed(61), Random(32))));

        // Last: they end sign-ins.
        await api.SignOutOtherDevicesAsync();
        await Harness.UntilAsync(() => second.Session.State == AccountState.SignedOut);
        await api.DeleteDeviceAsync((await api.GetDevicesAsync()).First(device => !device.Current).Id);
        await first.Session.SignOutAsync();
        Assert.Contains(copera.Calls, call => call is { Route: "POST /oauth/revoke", Status: 200 });

        Assert.Empty(Route.All.Select(route => route.Name).Except(copera.Calls.Select(call => call.Route)));
        Assert.DoesNotContain(copera.Calls, call => call.Status == 500);
    }

    private static async Task SharingAsync(HttpCopera copera, HttpDevice owner, HttpDevice member)
    {
        var (api, proof) = (owner.Api, owner.Proof);
        var vault = await owner.Repository.CreateSharedVaultAsync("Team");
        ObjectId team;
        lock (copera.Server.Gate)
        {
            team = copera.Server.CreateTeam("Operations", member.UserId);
        }

        Assert.Equal("Operations", Assert.Single((await api.GetDirectoryTeamsAsync("oper")).Items).Name);
        Assert.Equal(1, (await api.PutAccessAsync(vault.Id, new ApiPutAccessRequest(ApiPrincipalType.Team, team, ApiRole.Editor), proof)).MemberCount);
        Assert.Equal(ApiRole.Manager, (await api.UpdateAccessAsync(vault.Id, ApiPrincipalType.Team, team, ApiRole.Manager, proof)).Role);
        await Harness.UntilAsync(() => member.Repository.GetStatus(vault.Id)?.Phase == VaultPhase.Synced);
        Assert.Equal(member.UserId, (await api.GetMembersAsync(vault.Id))[1].UserId);
        var refused = await Assert.ThrowsAsync<ApiException>(() => member.Api.LeaveVaultAsync(vault.Id));
        Assert.Equal((ApiErrorCode.TeamMember, team), (refused.Code, Assert.Single(refused.TeamIds)));
        await owner.Repository.AddAccessAsync(vault.Id, ApiPrincipalType.User, member.UserId, ApiRole.Editor);
        Assert.Equal(2, (await api.GetAccessAsync(vault.Id)).Count);
        await api.DeleteAccessAsync(vault.Id, ApiPrincipalType.Team, team);
        Assert.Equal("Renamed", (await api.RenameVaultAsync(vault.Id, "Renamed")).Name);

        var (kept, dropped) = (ItemId.NewId(), ItemId.NewId());
        var batch = await api.BatchAsync(vault.Id, new ApiBatchRequest(1, [new(kept, 0, Sealed(93), false), new(dropped, 0, null, true)]));
        Assert.Equal([(1L, false), (1L, true)], batch.Items.Select(item => (item.Rev, item.Deleted)));
        var stale = await Assert.ThrowsAsync<ApiException>(() =>
            api.BatchAsync(vault.Id, new ApiBatchRequest(1, [new(kept, 0, Sealed(93), false)])));
        Assert.Equal(new ApiRevConflict(kept.ToString(), 1), Assert.Single(stale.Conflicts));
        Assert.Equal(2, (await api.PutItemAsync(vault.Id, kept, new ApiPutItemRequest(1, 1, Sealed(157)))).Rev);
        var conflict = await Assert.ThrowsAsync<ApiException>(() => api.PutItemAsync(vault.Id, kept, new ApiPutItemRequest(1, 1, Sealed(93))));
        Assert.Equal((409, 2L), (conflict.Status, conflict.Rev));
        var mismatch = await Assert.ThrowsAsync<ApiException>(() => api.PutItemAsync(vault.Id, kept, new ApiPutItemRequest(2, 9, Sealed(93))));
        Assert.Equal((ApiErrorCode.KeyVersionMismatch, 1L), (mismatch.Code, mismatch.KeyVersion));
        Assert.True(await api.DeleteItemAsync(vault.Id, kept, 2) is { Deleted: true, Blob: null, Rev: 3 });
        Assert.Equal(2, (await api.GetChangesAsync(vault.Id, 0, 10)).Items.Count);

        await owner.Repository.RotateKeysAsync(vault.Id);
        Assert.Equal(2, (await api.GetVaultAsync(vault.Id)).KeyVersion);
        await member.Api.LeaveVaultAsync(vault.Id);
        await owner.Repository.DeleteVaultAsync(vault.Id);

        var given = await owner.Repository.CreateSharedVaultAsync("Given away");
        await owner.Repository.AddAccessAsync(given.Id, ApiPrincipalType.User, member.UserId, ApiRole.Editor);
        await Harness.UntilAsync(() => member.Repository.GetStatus(given.Id)?.Phase == VaultPhase.Synced);
        await owner.Repository.TransferOwnershipAsync(given.Id, member.UserId);
        Assert.Equal(ApiRole.Manager, (await api.GetVaultAsync(given.Id)).Me.Role);
    }

    private static async Task VerificationAsync(HttpDevice owner, HttpDevice member)
    {
        var vault = (await member.Repository.GetVaultsAsync()).Single(vault => vault.Name == "Given away").Id;
        var (initiator, responder) = (member.Api, owner.Api);
        var id = (await initiator.CreateVerificationAsync(vault, owner.UserId)).Id;
        Assert.Equal(id, (await Assert.ThrowsAsync<ApiException>(() => responder.CreateVerificationAsync(vault, member.UserId))).VerificationId);
        Assert.Equal(id, Assert.Single((await responder.GetVerificationsAsync()).Incoming).Id);
        await responder.AcceptVerificationAsync(id, Random(32));
        Assert.Equal(2, (await initiator.RestartVerificationAsync(id)).Round);

        var nonce = RandomNumberGenerator.GetBytes(32);
        var key = Base64Url.Decode((await responder.GetIdentityAsync(owner.UserId)).IdentityPublicKey)!;
        await responder.AcceptVerificationAsync(id, FakeServer.Hash("invite-commit", id.ToByteArray(), vault.ToByteArray(), key, nonce));
        await initiator.RespondVerificationAsync(id, 2, Random(32));
        Assert.Equal(ApiVerificationStatus.Revealed, (await responder.RevealVerificationAsync(id, 2, Base64Url.Encode(nonce))).Status);
        Assert.True((await initiator.ConfirmVerificationAsync(id, 2, Sealed(94), member.Proof)).InitiatorConfirmed);
        Assert.Equal(ApiVerificationStatus.Completed, (await responder.ConfirmVerificationAsync(id, 2, Sealed(94), owner.Proof)).Status);
        Assert.Equal(ApiVerificationStatus.Completed, (await initiator.GetVerificationAsync(id)).Status);

        Assert.Equal(ApiVerificationStatus.Declined, (await responder.DeclineVerificationAsync((await initiator.CreateVerificationAsync(vault, owner.UserId)).Id)).Status);
        Assert.Equal(ApiVerificationStatus.Cancelled, (await initiator.CancelVerificationAsync((await initiator.CreateVerificationAsync(vault, owner.UserId)).Id)).Status);
    }

    private static async Task PairingAsync(HttpCopera copera, HttpDevice approver)
    {
        await using var newcomer = new HttpDevice(copera, "alice@example.com");
        await newcomer.SignInAsync();
        var (key, nonce) = (Harness.StrangerKey(), RandomNumberGenerator.GetBytes(32));
        var commitment = FakeServer.Hash("pair-commit", Base64Url.Decode(key)!, nonce);
        var denied = await newcomer.Api.CreatePairingAsync(key, commitment);
        Assert.Equal(ApiPairingStatus.Denied, (await approver.Api.DenyPairingAsync(denied.Id)).Status);

        var id = (await newcomer.Api.CreatePairingAsync(key, commitment)).Id;
        Assert.Equal(id, Assert.Single(await approver.Api.GetOpenPairingsAsync()).Id);
        await approver.Api.RespondPairingAsync(id, Harness.StrangerKey());
        await newcomer.Api.RevealPairingAsync(id, Base64Url.Encode(nonce));
        await approver.Api.ApprovePairingAsync(id, Sealed(61), approver.Proof);
        Assert.True(await newcomer.Api.GetPairingAsync(id) is { Status: ApiPairingStatus.Approved, Grant: not null });
    }

    private static IEnumerable<string> NamesOf(string shape) => Contract.Shapes[shape].Select(field => field.Name);

    private static string Random(int size) => Base64Url.Encode(RandomNumberGenerator.GetBytes(size));

    /// <summary>Has the format byte of a sealed box, and nothing in it.</summary>
    private static string Sealed(int size) => Base64Url.Encode([1, .. RandomNumberGenerator.GetBytes(size - 1)]);
}
