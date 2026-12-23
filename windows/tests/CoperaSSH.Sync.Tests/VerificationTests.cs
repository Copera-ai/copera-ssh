using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>Comparing security codes (docs/E2E-vaults.md §7).</summary>
public class VerificationTests
{
    [Fact]
    public void Matching_codes_make_both_pins_verified_and_they_stay_so() => UiThread.Run(async () =>
    {
        await using var pair = await Pair.CreateAsync();
        await pair.CompleteAsync();
        var (shared, owner, member) = pair;
        Assert.Equal((ApiPinKind.Verified, ApiPinKind.Verified), (shared.PinBy(owner, member), shared.PinBy(member, owner)));
        Assert.Equal(MemberKeyStatus.Verified, await shared.KeyStatusAsync(member, seenBy: owner));
        Assert.Equal(ApiVerificationStatus.Completed, Assert.Single((await owner.Repository.GetVerificationsAsync()).Outgoing).Status);
        await owner.Repository.RotateKeysAsync(shared.Id);
        await member.SyncAsync();
        Assert.Equal(VaultPhase.Synced, shared.PhaseOf(member));
        Assert.Equal((ApiPinKind.Verified, ApiPinKind.Verified), (shared.PinBy(owner, member), shared.PinBy(member, owner)));
    });

    [Fact]
    public void A_verified_pin_that_does_not_open_counts_as_a_changed_key() => UiThread.Run(async () =>
    {
        await using var pair = await Pair.CreateAsync();
        await pair.CompleteAsync();
        var (shared, owner, member) = pair;
        var key = Base64Url.Decode(shared.Server.Users[member.UserId].Bundle!.IdentityPublicKey)!;

        // A pin made on first use, shown as a verified one.
        var forged = Base64Url.Encode(await owner.Repository.RunWithKeys(keys => Pin.Create(PinKind.Tofu, keys.AccountKey, shared.Id, member.UserId, key)));
        var pins = shared.State.Pins;
        shared.OnServer(_ => pins[(owner.UserId, member.UserId)] = pins[(owner.UserId, member.UserId)] with { Pin = forged });
        Assert.Equal(MemberKeyStatus.KeyChanged, await shared.KeyStatusAsync(member, seenBy: owner));
        await owner.Repository.RotateKeysAsync(shared.Id);
        Assert.Equal((ApiPinKind.Verified, forged), (pins[(owner.UserId, member.UserId)].Kind, pins[(owner.UserId, member.UserId)].Pin));
        Assert.Equal(ApiMemberState.Pending, shared.State.Member(member.UserId)!.State);
    });

    [Fact]
    public void Codes_that_do_not_match_start_a_new_round() => UiThread.Run(async () =>
    {
        await using var pair = await Pair.CreateAsync();
        await pair.Responder.AcceptAsync();
        await pair.CodesAsync();
        await pair.Initiator.RejectCodeAsync();
        Assert.IsType<VerificationState.WaitingForOther>(pair.Initiator.State);
        await UiThread.Until(() => pair.Responder.State is VerificationState.Incoming);
        Assert.Equal(2, pair.Responder.Verification.Round);
        await pair.CompleteAsync();
        Assert.Equal(2, pair.Initiator.Verification.Round);
    });

    [Fact]
    public void A_new_round_before_confirming_stops_both_sides() => UiThread.Run(async () =>
    {
        await using var pair = await Pair.CreateAsync();
        await pair.Responder.AcceptAsync();
        await pair.CodesAsync();
        pair.Initiator.Dispose();
        pair.Responder.Dispose();
        await pair.Member.Api.RestartVerificationAsync(pair.Initiator.Verification.Id);
        await pair.Initiator.ConfirmAsync();
        await pair.Responder.ConfirmAsync();
        Assert.All([pair.Initiator, pair.Responder], flow =>
            Assert.Equal(SyncError.VerificationRoundChanged, Assert.IsType<VerificationState.Failed>(flow.State).Error));
        Assert.Equal(ApiPinKind.Tofu, pair.Shared.PinBy(pair.Owner, pair.Member));
    });

    [Fact]
    public void A_key_swapped_after_the_codes_were_shown_is_not_pinned() => UiThread.Run(async () =>
    {
        await using var pair = await Pair.CreateAsync();
        await pair.Responder.AcceptAsync();
        await pair.CodesAsync();
        pair.Initiator.Dispose();
        var id = pair.Initiator.Verification.Id;
        pair.Shared.OnServer(server => server.Verifications[id] = server.Verifications[id] with { ResponderPublicKey = Harness.StrangerKey() });
        await pair.Initiator.ConfirmAsync();
        Assert.Equal(SyncError.VerificationRoundChanged, Assert.IsType<VerificationState.Failed>(pair.Initiator.State).Error);
        Assert.Equal(ApiPinKind.Tofu, pair.Shared.PinBy(pair.Owner, pair.Member));
    });

    [Fact]
    public void A_reveal_that_does_not_open_the_commitment_stops_and_restarts() => UiThread.Run(async () =>
    {
        await using var pair = await Pair.CreateAsync(startInitiator: false);
        var id = pair.Initiator.Verification.Id;
        await pair.Responder.AcceptAsync();
        await pair.Initiator.StepAsync();
        await UiThread.Until(() => pair.Shared.Server.Verifications[id].Status == ApiVerificationStatus.Revealed);
        pair.Shared.OnServer(server => server.Verifications[id] = server.Verifications[id] with { ResponderNonce = Base64Url.Encode(new byte[32]) });
        await pair.Initiator.StepAsync();
        Assert.Equal(SyncError.CommitmentMismatch, Assert.IsType<VerificationState.Failed>(pair.Initiator.State).Error);
        Assert.Equal(2, pair.Shared.Server.Verifications[id].Round);
    });

    [Fact]
    public void A_key_that_is_not_the_pinned_one_is_caught() => UiThread.Run(async () =>
    {
        await using var pair = await Pair.CreateAsync();
        pair.Shared.OnServer(server => server.ReplaceIdentityKey(pair.Member.UserId, Harness.StrangerKey()));
        await pair.Responder.AcceptAsync();
        await UiThread.Until(() => pair.Initiator.State is VerificationState.Failed { Error: SyncError.SecurityKeyChanged });
    });

    [Theory]
    [InlineData(true, false)]
    [InlineData(false, false)]
    [InlineData(true, true)]
    [InlineData(false, true)]
    public void Only_this_user_can_make_someone_verified_not_the_server(bool isInitiators, bool showsCode) => UiThread.Run(async () =>
    {
        await using var pair = await Pair.CreateAsync(startInitiator: showsCode);
        if (showsCode)
        {
            await pair.Responder.AcceptAsync();
            await pair.CodesAsync();
        }

        var (flow, device, other) = isInitiators ? (pair.Initiator, pair.Owner, pair.Member) : (pair.Responder, pair.Member, pair.Owner);
        var id = flow.Verification.Id;
        pair.Shared.OnServer(server => server.Verifications[id] = server.Verifications[id] with
        {
            Status = ApiVerificationStatus.Completed,
            InitiatorConfirmed = true,
            ResponderConfirmed = true,
        });
        await flow.StepAsync();
        await UiThread.Until(() => flow.State.IsFinal);
        Assert.Equal(new VerificationState.Failed(SyncError.VerificationNotCompared), flow.State);

        using var opened = device.Repository.CreateVerificationFlow(pair.Shared.Server.Verifications[id]);
        Assert.False(opened.State.IsFinal);
        await opened.StepAsync();
        Assert.Equal(new VerificationState.Failed(SyncError.VerificationNotCompared), opened.State);
        Assert.Equal(MemberKeyStatus.Unverified, await pair.Shared.KeyStatusAsync(other, seenBy: device));
    });

    [Fact]
    public void A_verification_completed_before_a_restart_still_shows_unless_the_key_changed() => UiThread.Run(async () =>
    {
        await using var pair = await Pair.CreateAsync();
        await pair.CompleteAsync();
        var (shared, owner, member) = pair;
        var verification = shared.Server.Verifications[pair.Initiator.Verification.Id];
        using var again = owner.Repository.CreateVerificationFlow(verification);
        await again.StepAsync();
        Assert.IsType<VerificationState.Completed>(again.State);

        shared.OnServer(server => server.ReplaceIdentityKey(member.UserId, Harness.StrangerKey()));
        using var changed = owner.Repository.CreateVerificationFlow(verification);
        await changed.StepAsync();
        Assert.Equal(new VerificationState.Failed(SyncError.VerificationNotCompared), changed.State);
    });

    [Fact]
    public void Declining_and_cancelling_end_it() => UiThread.Run(async () =>
    {
        await using var pair = await Pair.CreateAsync();
        await pair.Responder.DeclineAsync();
        Assert.Equal(new VerificationState.Ended(ApiVerificationStatus.Declined), pair.Responder.State);
        await UiThread.Until(() => pair.Initiator.State == new VerificationState.Ended(ApiVerificationStatus.Declined));

        var repository = pair.Owner.Repository;
        var again = await repository.StartVerificationAsync(pair.Shared.Id, pair.Member.UserId);
        var open = await Assert.ThrowsAsync<ApiException>(() => repository.StartVerificationAsync(pair.Shared.Id, pair.Member.UserId));
        Assert.Equal((ApiErrorCode.VerificationOpen, again.Id), (open.Code, open.VerificationId));
        using var flow = repository.CreateVerificationFlow(again);
        await flow.CancelAsync();
        Assert.Equal(new VerificationState.Ended(ApiVerificationStatus.Cancelled), flow.State);
    });

    /// <summary>An owner who asked a member to compare codes.</summary>
    internal sealed record Pair(SharedVault Shared, TestDevice Member, VerificationFlow Initiator, VerificationFlow Responder) : IAsyncDisposable
    {
        internal TestDevice Owner => Shared.Owner;

        internal static async Task<Pair> CreateAsync(bool startInitiator = true)
        {
            var shared = await SharedVault.CreateAsync();
            var member = await shared.AddAsync("member");
            var started = await shared.Owner.Repository.StartVerificationAsync(shared.Id, member.UserId);
            var incoming = Assert.Single((await member.Repository.GetVerificationsAsync()).Incoming);
            var pair = new Pair(shared, member, Flow(shared.Owner, started), Flow(member, incoming));
            Assert.Equal((true, "member"), (pair.Initiator.IsInitiator, pair.Initiator.OtherName));
            Assert.Equal((false, "owner"), (pair.Responder.IsInitiator, pair.Responder.OtherName));
            Assert.IsType<VerificationState.Incoming>(pair.Responder.State);
            if (startInitiator)
            {
                pair.Initiator.Start();
            }

            return pair;
        }

        public void Deconstruct(out SharedVault shared, out TestDevice owner, out TestDevice member) => (shared, owner, member) = (Shared, Owner, Member);

        /// <summary>Until both sides show a code: the same one.</summary>
        internal async Task CodesAsync()
        {
            await UiThread.Until(() => Initiator.State is VerificationState.ShowCode && Responder.State is VerificationState.ShowCode);
            Assert.Equal(Initiator.State, Responder.State);
        }

        internal async Task CompleteAsync()
        {
            await Responder.AcceptAsync();
            await CodesAsync();
            await Initiator.ConfirmAsync();
            Assert.IsType<VerificationState.WaitingForOtherConfirm>(Initiator.State);
            await Responder.ConfirmAsync();
            Assert.IsType<VerificationState.Completed>(Responder.State);
            await UiThread.Until(() => Initiator.State is VerificationState.Completed);
        }

        public async ValueTask DisposeAsync()
        {
            Initiator.Dispose();
            Responder.Dispose();
            await Owner.DisposeAsync();
            await Member.DisposeAsync();
        }

        private static VerificationFlow Flow(TestDevice device, ApiVerification verification) =>
            new(device.Repository, verification) { PollInterval = TimeSpan.FromMilliseconds(10) };
    }
}
