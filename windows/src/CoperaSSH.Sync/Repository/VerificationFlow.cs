using System.Security.Cryptography;
using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

/// <summary>
/// The optional security-code check between two members of a shared vault (docs/E2E-vaults.md §7), from either side. The
/// initiator plays the "owner" (<c>nO</c>), the responder the "invitee" (<c>nI</c>, commitment). Each side keeps its nonce in
/// memory, ties every call to the round it read, and confirms only what the code on the screen was computed from.
/// </summary>
/// <remarks>Create and use it on the UI thread: every continuation comes back there, so there are no locks.</remarks>
public sealed class VerificationFlow : ObservableObject, IDisposable
{
    private readonly SyncedVaultRepository _repository;
    private readonly ISyncApi _api;
    private readonly SemaphoreSlim _wake = new(0, 1);
    private readonly SynchronizationContext _context;

    /// <summary>
    /// What this side agreed to: the person and the vault it chose, or the request the user accepted. The code, the commitment
    /// and the pin use these, never those of a later answer.
    /// </summary>
    private readonly (ObjectId Id, ObjectId VaultId, ObjectId InitiatorId, ObjectId ResponderId) _agreed;
    private CancellationTokenSource? _polling;
    private VerificationState _state;
    private Round? _round;

    /// <summary>The responder's round while the server's answer to its commitment is missing.</summary>
    private Round? _accepting;

    /// <summary>Sent with "Codes match": it counts as soon as the server is known to have it.</summary>
    private byte[]? _verifiedPin;

    /// <summary>Grows with every user action, so the answer of a poll that was on its way is dropped.</summary>
    private int _epoch;
    private bool _acting;

    internal VerificationFlow(SyncedVaultRepository repository, ApiVerification verification)
    {
        _repository = repository;
        _api = repository.Api;
        _context = SynchronizationContext.Current ?? throw new InvalidOperationException("VerificationFlow needs a UI thread");
        Verification = verification;
        _agreed = PartiesOf(verification);
        IsInitiator = verification.InitiatorId == repository.UserId;
        OtherName = IsInitiator ? verification.ResponderName : verification.InitiatorName;
        _state = verification.Status switch
        {
            _ when OtherId == repository.UserId || (!IsInitiator && verification.ResponderId != repository.UserId) =>
                new VerificationState.Failed(SyncError.MalformedServerData), // Not between this user and someone else.
            ApiVerificationStatus.Completed => new VerificationState.WaitingForOther(), // The first poll finds out if it is so.
            ApiVerificationStatus.Declined or ApiVerificationStatus.Cancelled or ApiVerificationStatus.Expired =>
                new VerificationState.Ended(verification.Status),
            _ => Beginning,
        };
    }

    public bool IsInitiator { get; }

    public ApiVerification Verification { get; private set; }

    public string OtherName { get; }

    public VerificationState State
    {
        get => _state;
        private set => SetProperty(ref _state, value);
    }

    internal TimeSpan PollInterval { get; init; } = TimeSpan.FromSeconds(2);

    private ObjectId OtherId => IsInitiator ? _agreed.ResponderId : _agreed.InitiatorId;

    private VerificationState Beginning => IsInitiator ? new VerificationState.WaitingForOther() : new VerificationState.Incoming();

    /// <summary>Follows the verification until it is over. This side's own steps happen by themselves.</summary>
    public void Start()
    {
        if (_polling is null && !State.IsFinal)
        {
            _polling = new CancellationTokenSource();
            _repository.Notified += OnNotified;
            _ = PollAsync(_polling.Token);
        }
    }

    /// <summary>Stops following it. The verification itself goes on.</summary>
    public void Dispose()
    {
        if (_polling is not null)
        {
            _repository.Notified -= OnNotified;
            _polling.Cancel();
            _polling.Dispose();
            _polling = null;
            _epoch++; // The answer of a poll that was on its way is dropped.
        }
    }

    /// <summary>Responder: checks the initiator's key against the pin, if there is one, and commits to a fresh nonce.</summary>
    public Task AcceptAsync() => ActAsync(async () =>
    {
        try
        {
            Follow(await _api.GetVerificationAsync(_agreed.Id));
            if (!ResumeAccepted())
            {
                if (Verification.Status != ApiVerificationStatus.Pending)
                {
                    throw new SyncException(SyncError.InvalidState, "not pending");
                }

                var initiatorKey = Codec.Bytes(Verification.InitiatorPublicKey, "initiator key");
                await _repository.CheckPinnedKeyAsync(_agreed.VaultId, OtherId, initiatorKey);
                var number = Verification.Round;
                if (_accepting is null || _accepting.Number != number || !_accepting.OtherKey.AsSpan().SequenceEqual(initiatorKey))
                {
                    _accepting = await _repository.RunWithKeys(keys =>
                    {
                        var nonce = RandomNumberGenerator.GetBytes(Protocol.ProtocolNonceSize);
                        var commitment = Invitation.Commitment(_agreed.Id, _agreed.VaultId, keys.IdentityKey.PublicKey, nonce);
                        return new Round(number, nonce, keys.IdentityKey.PublicKey, initiatorKey, commitment);
                    });
                }

                Follow(await _api.AcceptVerificationAsync(_agreed.Id, Base64Url.Encode(_accepting.Commitment)));
                (_round, _accepting) = (_accepting with { Number = Verification.Round }, null);
            }

            State = new VerificationState.WaitingForOther();
            Start();
        }
        catch (Exception exception)
        {
            HandleFailure(exception);
            if (_accepting is not null)
            {
                Start(); // It may have arrived: the polls tell.
            }
        }
    });

    /// <summary>Responder.</summary>
    public Task DeclineAsync() => EndAsync(ApiVerificationStatus.Declined, () => _api.DeclineVerificationAsync(_agreed.Id));

    /// <summary>Initiator.</summary>
    public Task CancelAsync() => EndAsync(ApiVerificationStatus.Cancelled, () => _api.CancelVerificationAsync(_agreed.Id));

    /// <summary>
    /// "Codes match": fetches the verification again, stops when it is not exactly what the code covered, and pins the key of
    /// the person compared, as this round used it. The device remembers that pin.
    /// </summary>
    public Task ConfirmAsync() => ActAsync(async () =>
    {
        if (State is not VerificationState.ShowCode || _round is not { OtherNonce: { } otherNonce } round)
        {
            return;
        }

        try
        {
            Follow(await _api.GetVerificationAsync(_agreed.Id));
            if (_verifiedPin is not null && HasConfirmed && Verification.Round == round.Number)
            {
                // The answer to the first try was lost.
                await RememberPinAsync();
            }
            else if (Covers(round, otherNonce, Verification))
            {
                var pin = await _repository.RunWithKeys(keys =>
                    (Bytes: Pin.Create(PinKind.Verified, keys.AccountKey, _agreed.VaultId, OtherId, round.OtherKey), keys.Proof));
                _verifiedPin = pin.Bytes;
                Follow(await _api.ConfirmVerificationAsync(_agreed.Id, round.Number, Base64Url.Encode(pin.Bytes), pin.Proof));
                await RememberPinAsync();
            }
            else
            {
                throw new SyncException(SyncError.VerificationRoundChanged);
            }

            _round = round with { IsConfirmed = true };
            if (Verification.Status == ApiVerificationStatus.Completed)
            {
                await FinishAsync(new VerificationState.Completed());
            }
            else
            {
                State = new VerificationState.WaitingForOtherConfirm();
            }
        }
        catch (ApiException exception) when (exception.Code == ApiErrorCode.VerificationState)
        {
            HandleFailure(new SyncException(SyncError.VerificationRoundChanged, innerException: exception));
        }
        catch (Exception exception)
        {
            HandleFailure(exception);
        }
    });

    /// <summary>"Codes don't match": a new round. Say that someone may be intercepting the verification.</summary>
    public Task RejectCodeAsync() => ActAsync(async () =>
    {
        try
        {
            await RestartAsync();
        }
        catch (Exception exception)
        {
            HandleFailure(exception);
        }
    });

    /// <summary>One poll: fetch, and do this side's next step.</summary>
    internal async Task StepAsync()
    {
        if (_acting || State.IsFinal)
        {
            return;
        }

        var epoch = _epoch;
        try
        {
            var current = await _api.GetVerificationAsync(_agreed.Id);
            if (epoch == _epoch)
            {
                Follow(current);
                await AdvanceAsync(current);
            }
        }
        catch (Exception exception)
        {
            if (epoch == _epoch)
            {
                HandleFailure(exception);
            }
        }
    }

    private async Task PollAsync(CancellationToken cancellationToken)
    {
        try
        {
            while (!State.IsFinal)
            {
                cancellationToken.ThrowIfCancellationRequested(); // The wait may have ended just before Dispose.
                await StepAsync();
                await _wake.WaitAsync(PollInterval, cancellationToken);
            }

            Dispose();
        }
        catch (OperationCanceledException)
        {
            // Stopped.
        }
    }

    private void OnNotified(object? sender, SyncNotification notification)
    {
        if (notification is SyncNotification.Verification change && change.Id == Verification.Id)
        {
            _context.Post(
                _ =>
                {
                    if (_wake.CurrentCount == 0)
                    {
                        _wake.Release();
                    }
                },
                null);
        }
    }

    /// <summary>A user action. Polls wait, and one on its way is dropped. A second action at the same time does nothing.</summary>
    private async Task ActAsync(Func<Task> action)
    {
        if (_acting || State.IsFinal)
        {
            return;
        }

        _epoch++;
        _acting = true;
        try
        {
            await action();
        }
        finally
        {
            _acting = false;
            _epoch++;
        }
    }

    private Task EndAsync(ApiVerificationStatus status, Func<Task<ApiVerification>> end) => ActAsync(async () =>
    {
        try
        {
            Follow(await end());
        }
        catch (Exception exception) when (exception is ApiException or ApiClientException or SignInException or SyncException)
        {
            // It expires on its own.
        }

        await FinishAsync(new VerificationState.Ended(status));
    });

    private async Task AdvanceAsync(ApiVerification current)
    {
        if (_round is not null && _round.Number != current.Round)
        {
            (_round, _verifiedPin) = (null, null);
        }

        ResumeAccepted();
        if (_verifiedPin is not null && HasConfirmed && _round is { IsConfirmed: false } confirmed)
        {
            await RememberPinAsync(); // "Codes match" arrived, its answer did not.
            _round = confirmed with { IsConfirmed = true };
        }

        switch (current.Status, IsInitiator)
        {
            case (ApiVerificationStatus.Completed, _):
                // Never on the server's word: this user compared the codes here, or their own pin says that they did.
                var isProven = _round is { IsConfirmed: true } || await _repository.IsVerifiedAsync(_agreed.VaultId, OtherId);
                await FinishAsync(isProven ? new VerificationState.Completed() : new VerificationState.Failed(SyncError.VerificationNotCompared));
                return;
            case (ApiVerificationStatus.Declined or ApiVerificationStatus.Cancelled or ApiVerificationStatus.Expired, _):
                await FinishAsync(new VerificationState.Ended(current.Status));
                return;
            case (ApiVerificationStatus.Pending, _):
                _round = null;
                State = Beginning;
                return;
            case (ApiVerificationStatus.Accepted, true):
                await RespondAsync(current);
                break;
            case (ApiVerificationStatus.Responded, false):
                await RevealAsync(current);
                break;
            case (ApiVerificationStatus.Revealed, true):
                await CheckRevealAsync(current);
                break;
            case (ApiVerificationStatus.Revealed, false) when _round is { OtherNonce: { } otherNonce, IsConfirmed: false } round:
                // Also when the answer to the reveal was lost: the code covers what the server has, or it is not shown.
                State = Covers(round, otherNonce, current)
                    ? new VerificationState.ShowCode(round.Code!)
                    : throw new SyncException(SyncError.VerificationRoundChanged);
                break;
            case (ApiVerificationStatus.Accepted or ApiVerificationStatus.Responded, _) when _round is null:
            case (ApiVerificationStatus.Revealed, false) when _round?.OtherNonce is null:
                // The app was restarted in the middle: this round's nonce is gone (§7.2).
                await RestartAsync();
                break;
        }

        if (_round is { IsConfirmed: true })
        {
            State = new VerificationState.WaitingForOtherConfirm();
        }
    }

    /// <summary>
    /// Initiator, step 3: keeps the key and the commitment as first received, and sends a fresh nonce. When the server did not
    /// get it, the same one goes out again: never two for one round.
    /// </summary>
    private async Task RespondAsync(ApiVerification current)
    {
        if (_round is null)
        {
            var responderKey = Codec.Bytes(current.ResponderPublicKey, "responder key");
            var commitment = Codec.Bytes(current.Commitment, "commitment");
            await _repository.CheckPinnedKeyAsync(_agreed.VaultId, OtherId, responderKey);
            var myKey = await _repository.RunWithKeys(keys => keys.IdentityKey.PublicKey);
            _round = new Round(current.Round, RandomNumberGenerator.GetBytes(Protocol.ProtocolNonceSize), myKey, responderKey, commitment);
        }

        Follow(await _api.RespondVerificationAsync(_agreed.Id, _round.Number, Base64Url.Encode(_round.Nonce)));
        State = new VerificationState.WaitingForOther();
    }

    /// <summary>Responder, step 4: reveals its nonce only after it has the other one, and takes only one of those.</summary>
    private async Task RevealAsync(ApiVerification current)
    {
        if (_round is not { } round)
        {
            await RestartAsync();
            return;
        }

        if (round.OtherNonce is null)
        {
            var nonce = Codec.Bytes(current.InitiatorNonce, "initiator nonce");
            round = round with
            {
                OtherNonce = nonce,
                Code = Invitation.SecurityCode(_agreed.Id, _agreed.VaultId, round.OtherKey, round.MyKey, nonce, round.Nonce),
            };
            _round = round;
        }

        // Also after a reveal that failed on the way: the same nonce again.
        Follow(await _api.RevealVerificationAsync(_agreed.Id, round.Number, Base64Url.Encode(round.Nonce)));
        State = new VerificationState.ShowCode(round.Code!);
    }

    /// <summary>Initiator, step 5: the revealed nonce must open the commitment before any code is shown.</summary>
    private async Task CheckRevealAsync(ApiVerification current)
    {
        if (_round is not { } round)
        {
            await RestartAsync();
            return;
        }

        if (round.OtherNonce is not null)
        {
            return;
        }

        var nonce = Codec.Bytes(current.ResponderNonce, "responder nonce");
        try
        {
            Invitation.VerifyCommitment(round.Commitment, _agreed.Id, _agreed.VaultId, round.OtherKey, nonce);
        }
        catch (VaultCryptoException exception)
        {
            await RestartAsync();
            throw new SyncException(SyncError.CommitmentMismatch, innerException: exception);
        }

        var code = Invitation.SecurityCode(_agreed.Id, _agreed.VaultId, round.MyKey, round.OtherKey, round.Nonce, nonce);
        _round = round with { OtherNonce = nonce, Code = code };
        State = new VerificationState.ShowCode(code);
    }

    /// <summary>This side confirmed, as the server tells it.</summary>
    private bool HasConfirmed => IsInitiator ? Verification.InitiatorConfirmed : Verification.ResponderConfirmed;

    private static (ObjectId Id, ObjectId VaultId, ObjectId InitiatorId, ObjectId ResponderId) PartiesOf(ApiVerification verification) =>
        (verification.Id, verification.VaultId, verification.InitiatorId, verification.ResponderId);

    /// <summary>Every answer goes through here: one about another vault or other people ends the flow.</summary>
    private void Follow(ApiVerification answer)
    {
        if (PartiesOf(answer) != _agreed)
        {
            throw new SyncException(SyncError.VerificationRoundChanged);
        }

        Verification = answer;
    }

    /// <summary>The server has the commitment whose answer was lost: goes on with its nonce.</summary>
    private bool ResumeAccepted()
    {
        if (_accepting is not { } round || Verification.Status == ApiVerificationStatus.Pending
            || Verification.Round != round.Number || Verification.Commitment != Base64Url.Encode(round.Commitment))
        {
            return false;
        }

        (_round, _accepting) = (round, null);
        return true;
    }

    private async Task RememberPinAsync()
    {
        if (_verifiedPin is { } pin)
        {
            _verifiedPin = null;
            await _repository.RememberVerifiedPinAsync(_agreed.VaultId, OtherId, pin);
        }
    }

    private bool Covers(Round round, byte[] otherNonce, ApiVerification current)
    {
        var (initiatorNonce, responderNonce) = IsInitiator ? (round.Nonce, otherNonce) : (otherNonce, round.Nonce);
        var (initiatorKey, responderKey) = IsInitiator ? (round.MyKey, round.OtherKey) : (round.OtherKey, round.MyKey);
        return current.Status == ApiVerificationStatus.Revealed && current.Round == round.Number
            && current.InitiatorNonce == Base64Url.Encode(initiatorNonce) && current.ResponderNonce == Base64Url.Encode(responderNonce)
            && current.InitiatorPublicKey == Base64Url.Encode(initiatorKey) && current.ResponderPublicKey == Base64Url.Encode(responderKey)
            && current.Commitment == Base64Url.Encode(round.Commitment);
    }

    private async Task RestartAsync()
    {
        (_round, _accepting, _verifiedPin) = (null, null, null);
        Follow(await _api.RestartVerificationAsync(_agreed.Id));
        State = Beginning;
    }

    private async Task FinishAsync(VerificationState final)
    {
        _round = null;
        State = final;
        if (final is VerificationState.Completed)
        {
            await _repository.SyncNowAsync(); // Picks up the new pins.
        }
    }

    private void HandleFailure(Exception exception)
    {
        switch (exception)
        {
            case SyncException failure:
                _round = null;
                State = new VerificationState.Failed(failure.Error);
                break;
            case VaultCryptoException:
                _round = null;
                State = new VerificationState.Failed(SyncError.MalformedServerData);
                break;
            case ApiException { Code: ApiErrorCode.VerificationExpired }:
                State = new VerificationState.Ended(ApiVerificationStatus.Expired);
                break;
            case ApiException { Code: ApiErrorCode.VerificationState or ApiErrorCode.CommitmentMismatch }:
                (_round, _verifiedPin) = (null, null); // The round moved: the next poll follows the server.
                break;
            case ApiException or ApiClientException or SignInException:
                break; // Offline or busy: the next poll tries again.
            default:
                State = new VerificationState.Failed(SyncError.InvalidState);
                break;
        }
    }

    /// <summary>What this side used in the current round, never the server's copy of it.</summary>
    /// <param name="Number">The server's round.</param>
    /// <param name="Nonce">This side's nonce.</param>
    /// <param name="MyKey">This user's identity key.</param>
    /// <param name="OtherKey">The other party's key, as this round uses it.</param>
    /// <param name="Commitment">As first received, or this side's own.</param>
    private sealed record Round(long Number, byte[] Nonce, byte[] MyKey, byte[] OtherKey, byte[] Commitment)
    {
        internal byte[]? OtherNonce { get; init; }

        internal string? Code { get; init; }

        internal bool IsConfirmed { get; init; }
    }
}
