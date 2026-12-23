using CoperaSSH.Api;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

// Device pairing (docs/E2E.md §5.3): the flows talk to the server, the session keeps the keys.
public sealed partial class AccountSession
{
    /// <summary>This PC asks another device of the account for approval. Call it on the UI thread.</summary>
    public PairingRequestFlow CreatePairingRequest() => new(this);

    /// <summary>
    /// This PC answers a request, from <see cref="GetPairingRequestsAsync"/> or a pending
    /// <see cref="SyncNotification.Pairing"/>. Call it on the UI thread.
    /// </summary>
    public PairingApprovalFlow CreatePairingApproval(ApiPairingRequest request) => new(this, request);

    /// <summary>What other devices are asking for now.</summary>
    public async Task<IReadOnlyList<ApiPairingRequest>> GetPairingRequestsAsync(CancellationToken cancellationToken = default) =>
        [.. (await _api.GetOpenPairingsAsync(cancellationToken)).Where(request => request.DeviceId != User?.DeviceId)];

    /// <summary>The caller disposes the key when the pairing is over.</summary>
    internal Task<IDeviceKey> GetPairingKeyAsync() => RunAsync(() =>
    {
        Require(AccountState.NeedsDeviceApproval);
        return Task.FromResult(GetOrCreateDeviceKey());
    });

    /// <summary>Opens the grant with the approver key kept at the reveal step, checks it (§4.5) and unlocks.</summary>
    internal Task FinishPairingAsync(PairingRequester requester, ApiDeviceGrant? grant) => RunAsync(async () =>
    {
        Require(AccountState.NeedsDeviceApproval);
        var (_, deviceId) = Binding();
        if (grant is null || await _api.GetKeyBundleAsync() is not { } bundle)
        {
            throw new SyncException(SyncError.MalformedServerData, "pairing grant");
        }

        AccountKey accountKey;
        try
        {
            accountKey = requester.OpenGrant(grant.ToCrypto(), deviceId);
        }
        catch (VaultCryptoException exception)
        {
            throw new SyncException(SyncError.KeysDoNotMatchAccount, innerException: exception);
        }

        StoreAndUnlock(accountKey, bundle);
    });

    /// <summary>The user compared the code: grants the account key, only to the device and commitment the code covered.</summary>
    internal Task ApprovePairingAsync(PairingApprover approver, ObjectId requestId) => RunAsync(async () =>
    {
        var context = _context ?? throw new SyncException(SyncError.Locked);
        var current = await _api.GetPairingAsync(requestId);
        DeviceGrant grant;
        try
        {
            grant = approver.Approve(
                context.AccountKey, Codec.Bytes(current.DevicePublicKey, "device key"), Codec.Bytes(current.Commitment, "commitment"));
        }
        catch (VaultCryptoException exception)
        {
            throw new SyncException(SyncError.CommitmentMismatch, innerException: exception);
        }

        await _api.ApprovePairingAsync(requestId, Base64Url.Encode(grant.Wrap), context.Proof);
    });
}
