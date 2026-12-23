using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

/// <summary>Where a pairing is, on either device.</summary>
public abstract record PairingState
{
    private PairingState()
    {
    }

    /// <summary>
    /// New device: "Open the app on a device where you're signed in to approve this PC." Approver: the other device has to
    /// answer.
    /// </summary>
    public sealed record Waiting : PairingState;

    /// <summary>New device: "Check that the numbers match on your other device."</summary>
    /// <param name="Code">As shown: <c>482 913</c>.</param>
    public sealed record ShowCode(string Code) : PairingState;

    /// <summary>
    /// Approver: "Allow [device]? Check these numbers match. It will be able to open all your vaults."
    /// </summary>
    public sealed record Confirm(string Code) : PairingState;

    public sealed record Approved : PairingState;

    public sealed record Denied : PairingState;

    /// <summary>Start again with a new flow.</summary>
    /// <param name="Error">What happened.</param>
    /// <param name="Message">For the user.</param>
    public sealed record Failed(SyncError Error, string Message) : PairingState;
}

/// <summary>What both sides of a pairing share: a state, a loop that asks the server, and one way to fail.</summary>
/// <remarks>Create and use a flow on the UI thread: every continuation comes back there.</remarks>
public abstract class PairingFlow : ObservableObject, IDisposable
{
    private readonly CancellationTokenSource _stop = new();
    private PairingState _state = new PairingState.Waiting();
    private bool _started;

    private protected PairingFlow(AccountSession session) => Session = session;

    public PairingState State
    {
        get => _state;
        private protected set => SetProperty(ref _state, value);
    }

    internal AccountSession Session { get; }

    private protected bool IsOver => State is PairingState.Approved or PairingState.Denied or PairingState.Failed;

    /// <summary>Runs the pairing. A failure is a state.</summary>
    public async Task StartAsync()
    {
        if (_started)
        {
            return;
        }

        _started = true;
        await AttemptAsync(() => RunAsync(_stop.Token));
    }

    /// <summary>Stops asking the server.</summary>
    public void Dispose()
    {
        Dispose(disposing: true);
        GC.SuppressFinalize(this);
    }

    private protected virtual void Dispose(bool disposing) => _stop.Cancel();

    private protected abstract Task RunAsync(CancellationToken cancellationToken);

    /// <summary>The request once it is in one of <paramref name="statuses"/>.</summary>
    private protected async Task<ApiPairingRequest> WaitForAsync(
        ObjectId requestId, CancellationToken cancellationToken, params ApiPairingStatus[] statuses)
    {
        while (true)
        {
            try
            {
                var request = await Session.Api.GetPairingAsync(requestId, cancellationToken);
                if (statuses.Contains(request.Status))
                {
                    return request;
                }

                if (request.Status is ApiPairingStatus.Denied or ApiPairingStatus.Expired)
                {
                    throw new SyncException(request.Status == ApiPairingStatus.Denied ? SyncError.PairingDenied : SyncError.PairingExpired);
                }
            }
            catch (Exception exception) when (exception is ApiClientException { Error: ApiClientError.Transport }
                or SignInException { Error: SignInError.Transport or SignInError.Http })
            {
                // A moment offline does not end a pairing; its expiry does.
            }

            await Task.Delay(Session.PollInterval, cancellationToken);
        }
    }

    private protected async Task AttemptAsync(Func<Task> work)
    {
        try
        {
            await work();
        }
        catch (Exception exception)
        {
            if (!_stop.IsCancellationRequested && !IsOver)
            {
                State = Failure(exception);
            }
        }
    }

    private protected async Task DenyAsync(ObjectId? requestId)
    {
        if (IsOver)
        {
            return;
        }

        State = new PairingState.Denied();
        Dispose();
        try
        {
            if (requestId is { } id)
            {
                await Session.Api.DenyPairingAsync(id);
            }
        }
        catch (Exception exception) when (exception is ApiException or ApiClientException or SignInException)
        {
            // It expires on its own.
        }
    }

    private static PairingState.Failed Failure(Exception exception)
    {
        var error = exception switch
        {
            SyncException failure => failure.Error,
            ApiException { Code: ApiErrorCode.PairingExpired } => SyncError.PairingExpired,
            ApiException { Code: ApiErrorCode.CommitmentMismatch } => SyncError.CommitmentMismatch,
            VaultCryptoException => SyncError.MalformedServerData,
            _ => SyncError.InvalidState,
        };
        var hasOwnMessage = error == SyncError.InvalidState && exception is ApiException or ApiClientException or SignInException;
        return new PairingState.Failed(error, hasOwnMessage ? exception.Message : SyncException.MessageFor(error));
    }
}

/// <summary>The new device: waits for an approver, shows the code, and unlocks when the other device allows it.</summary>
public sealed class PairingRequestFlow : PairingFlow
{
    private ObjectId? _requestId;

    internal PairingRequestFlow(AccountSession session)
        : base(session)
    {
    }

    /// <summary>"Cancel", or "The numbers don't match".</summary>
    public Task CancelAsync() => DenyAsync(_requestId);

    private protected override async Task RunAsync(CancellationToken cancellationToken)
    {
        using var deviceKey = await Session.GetPairingKeyAsync();
        var requester = new PairingRequester(deviceKey);
        ApiCreatedPairing created;
        try
        {
            created = await Session.Api.CreatePairingAsync(
                Base64Url.Encode(requester.DevicePublicKey), Base64Url.Encode(requester.Commitment), cancellationToken);
        }
        catch (ApiException exception) when (exception.Code == ApiErrorCode.PairingState)
        {
            throw new SyncException(SyncError.DeviceKeyLost, innerException: exception); // Only a device without a grant may ask.
        }

        _requestId = created.Id;
        var responded = await WaitForAsync(created.Id, cancellationToken, ApiPairingStatus.Responded);
        var (nonce, code) = requester.ReceiveResponse(created.Id, Codec.Bytes(responded.ApproverPublicKey, "approver key"));
        await Session.Api.RevealPairingAsync(created.Id, Base64Url.Encode(nonce), cancellationToken);
        State = new PairingState.ShowCode(code);
        var approved = await WaitForAsync(created.Id, cancellationToken, ApiPairingStatus.Approved);
        await Session.FinishPairingAsync(requester, approved.Grant);
        State = new PairingState.Approved();
    }
}

/// <summary>The device that holds the keys: answers a request, shows the code, and grants when the user allows it.</summary>
public sealed class PairingApprovalFlow : PairingFlow
{
    private PairingApprover? _approver;
    private bool _approving;

    internal PairingApprovalFlow(AccountSession session, ApiPairingRequest request)
        : base(session) => Request = request;

    /// <summary>As first received: everything later is checked against it.</summary>
    public ApiPairingRequest Request { get; }

    /// <summary>"Allow", in <see cref="PairingState.Confirm"/>.</summary>
    public async Task ApproveAsync()
    {
        if (State is not PairingState.Confirm || _approver is null || _approving)
        {
            return;
        }

        _approving = true;
        await AttemptAsync(async () =>
        {
            await Session.ApprovePairingAsync(_approver, Request.Id);
            State = new PairingState.Approved();
        });
        _approving = false;
    }

    /// <summary>"Deny", or "The numbers don't match".</summary>
    public Task DenyAsync() => DenyAsync(Request.Id);

    private protected override void Dispose(bool disposing)
    {
        base.Dispose(disposing);
        if (disposing && !_approving)
        {
            _approver?.Dispose();
        }
    }

    private protected override async Task RunAsync(CancellationToken cancellationToken)
    {
        _approver = new PairingApprover(
            Request.Id, Request.DeviceId, Codec.Bytes(Request.DevicePublicKey, "device key"), Codec.Bytes(Request.Commitment, "commitment"));
        await Session.Api.RespondPairingAsync(Request.Id, Base64Url.Encode(_approver.ApproverPublicKey), cancellationToken);
        var revealed = await WaitForAsync(Request.Id, cancellationToken, ApiPairingStatus.Revealed);
        string code;
        try
        {
            code = _approver.ReceiveReveal(Codec.Bytes(revealed.Nonce, "pairing nonce"));
        }
        catch (VaultCryptoException exception)
        {
            await Session.Api.DenyPairingAsync(Request.Id, cancellationToken);
            throw new SyncException(SyncError.CommitmentMismatch, innerException: exception);
        }

        State = new PairingState.Confirm(code);
    }
}
