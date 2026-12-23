using CoperaSSH.Api;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>A verification is about the people and the vault it started with (docs/E2E-vaults.md §7), and outlives lost calls (§7.2).</summary>
public class VerificationLossTests
{
    public static TheoryData<string> Fields => ["id", "vault", "initiator", "responder"];

    [Theory]
    [MemberData(nameof(Fields))]
    public void Only_the_person_and_the_vault_compared_are_confirmed(string field) => UiThread.Run(async () =>
    {
        await using var pair = await VerificationTests.Pair.CreateAsync();
        var (shared, owner, member) = pair;
        await using var other = await shared.AddAsync("other");
        await pair.Responder.AcceptAsync();
        await pair.CodesAsync();
        pair.Initiator.Dispose();
        pair.Responder.Dispose();
        var id = pair.Initiator.Verification.Id;
        shared.OnServer(server =>
        {
            var entry = server.Verifications[id];
            server.Verifications[id] = field switch
            {
                "id" => entry with { Id = ObjectId.NewId() },
                "vault" => entry with { VaultId = ObjectId.NewId() },
                "initiator" => entry with { InitiatorId = other.UserId },
                _ => entry with { ResponderId = other.UserId },
            };
            server.ReplaceIdentityKey(other.UserId, server.Users[member.UserId].Bundle!.IdentityPublicKey);
        });

        // The one the server still answers.
        var flow = field == "initiator" ? pair.Responder : pair.Initiator;
        await flow.ConfirmAsync();
        Assert.Equal(new VerificationState.Failed(SyncError.VerificationRoundChanged), flow.State);
        Assert.DoesNotContain(shared.State.Pins.Values, pin => pin.Kind == ApiPinKind.Verified);
    });

    [Fact]
    public async Task A_verification_with_someone_else_than_asked_for_is_not_started()
    {
        var shared = await SharedVault.CreateAsync();
        await using var owner = shared.Owner;
        await using var member = await shared.AddAsync("member");
        await using var other = await shared.AddAsync("other");
        var verification = await owner.Repository.StartVerificationAsync(shared.Id, member.UserId);
        UiThread.Run(() =>
        {
            using var flow = other.Repository.CreateVerificationFlow(verification);
            Assert.True(flow.State.IsFinal);
            return Task.CompletedTask;
        });
    }

    [Fact]
    public void The_same_nonce_goes_out_again_when_it_did_not_arrive() => UiThread.Run(async () =>
    {
        await using var pair = await VerificationTests.Pair.CreateAsync(startInitiator: false);
        await pair.Responder.AcceptAsync();
        pair.Owner.Api.DropCallOf = nameof(ISyncApi.RespondVerificationAsync);
        pair.Initiator.Start();
        await pair.CodesAsync();
        Assert.Equal(1, pair.Initiator.Verification.Round);
        var sent = pair.Owner.Api.BodiesOf(nameof(ISyncApi.RespondVerificationAsync));
        Assert.Equal(2, sent.Count);
        Assert.Single(sent.Distinct());
    });

    [Theory]
    [InlineData(nameof(ISyncApi.RespondVerificationAsync), true)]
    [InlineData(nameof(ISyncApi.RevealVerificationAsync), false)]
    [InlineData(nameof(ISyncApi.AcceptVerificationAsync), false)]
    public void A_lost_answer_does_not_end_the_round(string method, bool isInitiators) => UiThread.Run(async () =>
    {
        await using var pair = await VerificationTests.Pair.CreateAsync();
        (isInitiators ? pair.Owner : pair.Member).Api.LoseAnswerOf = method;
        await pair.Responder.AcceptAsync();
        await pair.CodesAsync();
        Assert.Equal(1, pair.Responder.Verification.Round);
    });

    [Fact]
    public void A_confirmation_whose_answer_was_lost_counts_and_its_pin_is_remembered() => UiThread.Run(async () =>
    {
        await using var pair = await VerificationTests.Pair.CreateAsync();
        var (shared, owner, member) = pair;
        await pair.Responder.AcceptAsync();
        await pair.CodesAsync();
        owner.Api.LoseAnswerOf = nameof(ISyncApi.ConfirmVerificationAsync);
        await pair.Initiator.ConfirmAsync();
        await UiThread.Until(() => pair.Initiator.State is VerificationState.WaitingForOtherConfirm);
        var key = shared.Server.Users[member.UserId].Bundle!.IdentityPublicKey;
        shared.OnServer(server =>
        {
            shared.State.Pins.Remove((owner.UserId, member.UserId));
            server.ReplaceIdentityKey(member.UserId, Harness.StrangerKey());
        });
        Assert.Equal(MemberKeyStatus.KeyChanged, await shared.KeyStatusAsync(member, seenBy: owner));
        shared.OnServer(server => server.ReplaceIdentityKey(member.UserId, key));
        Assert.Equal(MemberKeyStatus.Verified, await shared.KeyStatusAsync(member, seenBy: owner));
    });
}
