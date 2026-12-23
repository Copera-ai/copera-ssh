using CoperaSSH.Api;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

// Pairing (docs/api.md) and verifications (docs/api-sharing.md).
internal sealed partial class FakeServer
{
    private readonly Dictionary<ObjectId, (ObjectId UserId, ApiPairingRequest Request)> _pairings = [];

    internal Dictionary<ObjectId, ApiVerification> Verifications { get; } = [];

    /// <summary>Rewrites a request as a lying server would, without an event.</summary>
    internal void TamperPairing(Func<ApiPairingRequest, ApiPairingRequest> change)
    {
        var (id, entry) = _pairings.Single();
        _pairings[id] = (entry.UserId, change(entry.Request));
    }

    internal ApiCreatedPairing CreatePairing(Caller caller, string devicePublicKey, string commitment)
    {
        if (Users[caller.UserId].Bundle is null)
        {
            throw Fail(409, ApiErrorCode.KeysNotSetUp);
        }

        if (Devices[caller.DeviceId].Grant is not null)
        {
            throw Fail(409, ApiErrorCode.PairingState);
        }

        Bytes(devicePublicKey, 65);
        Bytes(commitment, 32);
        var request = Store(caller.UserId, new ApiPairingRequest(
            NewId(), caller.DeviceId, Devices[caller.DeviceId].Name, devicePublicKey, commitment, ApiPairingStatus.Pending, Date));
        return new ApiCreatedPairing(request.Id, request.ExpiresAt);
    }

    internal IReadOnlyList<ApiPairingRequest> GetOpenPairings(Caller caller) =>
        [.. _pairings.Values.Where(entry => entry.UserId == caller.UserId && IsOpen(entry.Request.Status)).Select(entry => entry.Request)];

    internal ApiPairingRequest GetPairing(Caller caller, ObjectId id) =>
        _pairings.TryGetValue(id, out var entry) && entry.UserId == caller.UserId ? entry.Request : throw Fail(400, ApiErrorCode.NotFound);

    internal ApiPairingRequest RespondPairing(Caller caller, ObjectId id, string approverPublicKey)
    {
        var request = GetPairing(caller, id);
        Require(Devices[caller.DeviceId].Grant is not null && caller.DeviceId != request.DeviceId, request, ApiPairingStatus.Pending);
        Bytes(approverPublicKey, 65);
        return Store(caller.UserId, request with
        {
            ApproverDeviceId = caller.DeviceId,
            ApproverPublicKey = approverPublicKey,
            Status = ApiPairingStatus.Responded,
        });
    }

    internal ApiPairingRequest RevealPairing(Caller caller, ObjectId id, string nonce)
    {
        var request = GetPairing(caller, id);
        Require(caller.DeviceId == request.DeviceId, request, ApiPairingStatus.Responded);
        if (Hash("pair-commit", Bytes(request.DevicePublicKey, 65), Bytes(nonce, 32)) != request.Commitment)
        {
            Store(caller.UserId, request with { Status = ApiPairingStatus.Denied });
            throw Fail(400, ApiErrorCode.CommitmentMismatch);
        }

        return Store(caller.UserId, request with { Nonce = nonce, Status = ApiPairingStatus.Revealed });
    }

    internal ApiPairingRequest ApprovePairing(Caller caller, ObjectId id, string wrap, string proof)
    {
        var request = GetPairing(caller, id);
        RequireProof(caller, proof);
        Require(caller.DeviceId == request.ApproverDeviceId, request, ApiPairingStatus.Revealed);
        var grant = new ApiDeviceGrant(request.ApproverPublicKey!, wrap);
        (Devices[request.DeviceId].Grant, Devices[request.DeviceId].PublicKey) = (grant, request.DevicePublicKey);
        return Store(caller.UserId, request with { Grant = grant, Status = ApiPairingStatus.Approved });
    }

    internal ApiPairingRequest DenyPairing(Caller caller, ObjectId id)
    {
        var request = GetPairing(caller, id);
        return IsOpen(request.Status)
            ? Store(caller.UserId, request with { Status = ApiPairingStatus.Denied })
            : throw Fail(409, ApiErrorCode.PairingState);
    }

    internal ApiVerification CreateVerification(Caller caller, ObjectId vaultId, ObjectId userId)
    {
        var vault = Known(vaultId, caller);
        if (vault.Kind != ApiVaultKind.Shared)
        {
            throw Fail(400, ApiErrorCode.PersonalVault);
        }

        if (userId == caller.UserId || vault.Member(userId) is null)
        {
            throw Fail(400, ApiErrorCode.NotFound);
        }

        var (me, other) = (Users[caller.UserId], Users[userId]);
        if (me.Bundle is null || other.Bundle is null)
        {
            throw Fail(409, ApiErrorCode.KeysNotSetUp);
        }

        var open = Verifications.Values.FirstOrDefault(entry => entry.VaultId == vaultId && IsOpen(entry.Status) && IsParty(caller, entry)
            && (entry.InitiatorId == userId || entry.ResponderId == userId));
        return open is null
            ? Store(new ApiVerification(
                NewId(), vaultId, vault.Name, me.Id, me.Name, other.Id, other.Name, me.Bundle.IdentityPublicKey, 1, false, false,
                ApiVerificationStatus.Pending, Date, Date))
            : throw new ApiException(409, ApiErrorCode.VerificationOpen) { VerificationId = open.Id };
    }

    internal ApiVerifications GetVerifications(Caller caller) => new(
        [.. Verifications.Values.Where(entry => entry.ResponderId == caller.UserId)],
        [.. Verifications.Values.Where(entry => entry.InitiatorId == caller.UserId)]);

    internal ApiVerification GetVerification(Caller caller, ObjectId id) =>
        Verifications.GetValueOrDefault(id) is { } entry && IsParty(caller, entry) ? entry : throw Fail(400, ApiErrorCode.NotFound);

    internal ApiVerification AcceptVerification(Caller caller, ObjectId id, string commitment)
    {
        var entry = GetVerification(caller, id);
        Require(caller.UserId == entry.ResponderId, entry, entry.Round, ApiVerificationStatus.Pending);
        Bytes(commitment, 32);
        return Store(entry with
        {
            ResponderPublicKey = Users[caller.UserId].Bundle!.IdentityPublicKey,
            Commitment = commitment,
            Status = ApiVerificationStatus.Accepted,
        });
    }

    internal ApiVerification RespondVerification(Caller caller, ObjectId id, long round, string nonce)
    {
        var entry = GetVerification(caller, id);
        Require(caller.UserId == entry.InitiatorId, entry, round, ApiVerificationStatus.Accepted);
        Bytes(nonce, 32);
        return Store(entry with { InitiatorNonce = nonce, Status = ApiVerificationStatus.Responded });
    }

    internal ApiVerification RevealVerification(Caller caller, ObjectId id, long round, string nonce)
    {
        var entry = GetVerification(caller, id);
        Require(caller.UserId == entry.ResponderId, entry, round, ApiVerificationStatus.Responded);
        var opened = Hash("invite-commit", id.ToByteArray(), entry.VaultId.ToByteArray(), Bytes(entry.ResponderPublicKey, 65), Bytes(nonce, 32));
        if (opened != entry.Commitment)
        {
            Store(NextRound(entry));
            throw Fail(400, ApiErrorCode.CommitmentMismatch);
        }

        return Store(entry with { ResponderNonce = nonce, Status = ApiVerificationStatus.Revealed });
    }

    internal ApiVerification ConfirmVerification(Caller caller, ObjectId id, long round, string pin, string proof)
    {
        var entry = GetVerification(caller, id);
        Require(true, entry, round, ApiVerificationStatus.Revealed);
        var isInitiator = caller.UserId == entry.InitiatorId;
        PutPin(caller, entry.VaultId, isInitiator ? entry.ResponderId : entry.InitiatorId, ApiPinKind.Verified, pin, proof);
        entry = isInitiator ? entry with { InitiatorConfirmed = true } : entry with { ResponderConfirmed = true };
        return Store(entry is { InitiatorConfirmed: true, ResponderConfirmed: true } ? entry with { Status = ApiVerificationStatus.Completed } : entry);
    }

    internal ApiVerification RestartVerification(Caller caller, ObjectId id)
    {
        var entry = GetVerification(caller, id);
        return IsOpen(entry.Status) ? Store(NextRound(entry)) : throw Fail(409, ApiErrorCode.VerificationState);
    }

    internal ApiVerification CloseVerification(Caller caller, ObjectId id, ApiVerificationStatus status)
    {
        var entry = GetVerification(caller, id);
        Require(caller.UserId == (status == ApiVerificationStatus.Declined ? entry.ResponderId : entry.InitiatorId), entry, entry.Round, entry.Status);
        return IsOpen(entry.Status) ? Store(entry with { Status = status }) : throw Fail(409, ApiErrorCode.VerificationState);
    }

    private static bool IsOpen(ApiPairingStatus status) =>
        status is ApiPairingStatus.Pending or ApiPairingStatus.Responded or ApiPairingStatus.Revealed;

    private static bool IsOpen(ApiVerificationStatus status) => status is ApiVerificationStatus.Pending or ApiVerificationStatus.Accepted
        or ApiVerificationStatus.Responded or ApiVerificationStatus.Revealed;

    private static bool IsParty(Caller caller, ApiVerification entry) => caller.UserId == entry.InitiatorId || caller.UserId == entry.ResponderId;

    private static void Require(bool isAllowed, ApiPairingRequest request, ApiPairingStatus status)
    {
        if (!isAllowed)
        {
            throw Fail(403, ApiErrorCode.Forbidden);
        }

        if (request.Status != status)
        {
            throw Fail(409, ApiErrorCode.PairingState);
        }
    }

    private static void Require(bool isAllowed, ApiVerification entry, long round, ApiVerificationStatus status)
    {
        if (!isAllowed)
        {
            throw Fail(403, ApiErrorCode.Forbidden);
        }

        if (entry.Status != status || entry.Round != round)
        {
            throw Fail(409, ApiErrorCode.VerificationState);
        }
    }

    private static ApiVerification NextRound(ApiVerification entry) => entry with
    {
        Status = ApiVerificationStatus.Pending,
        Round = entry.Round + 1,
        Commitment = null,
        InitiatorNonce = null,
        ResponderNonce = null,
        ResponderPublicKey = null,
        InitiatorConfirmed = false,
        ResponderConfirmed = false,
    };

    private ApiPairingRequest Store(ObjectId userId, ApiPairingRequest request)
    {
        _pairings[request.Id] = (userId, request);
        Send(new SyncEvent.PairingChanged(request), userId);
        return request;
    }

    private ApiVerification Store(ApiVerification entry)
    {
        Verifications[entry.Id] = entry;
        Send(new SyncEvent.VerificationChanged(entry.Id, entry.VaultId, entry.Status, entry.Round), entry.InitiatorId, entry.ResponderId);
        return entry;
    }
}
