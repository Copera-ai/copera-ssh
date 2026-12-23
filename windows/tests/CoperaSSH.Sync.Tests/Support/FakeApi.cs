using System.Collections.Concurrent;
using System.Runtime.CompilerServices;
using System.Threading.Channels;
using CoperaSSH.Api;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>One client of a <see cref="FakeServer"/>: its sign-in, its network, and a record of what it sent.</summary>
internal sealed class FakeApi(FakeServer server, string? email = null) : ISyncApi
{
    private readonly ConcurrentQueue<(string Name, string Body)> _calls = [];
    private volatile string? _token;

    public event EventHandler? SignedOut;

    public bool IsSignedIn => _token is not null;

    /// <summary>Who signs in at the consent page. <c>null</c> refuses it.</summary>
    internal string? Email { get; set; } = email;

    internal bool IsOffline { get; set; }

    /// <summary>Online, but the events do not arrive.</summary>
    internal bool IsDeaf { get; set; }

    /// <summary>The next call of this method does its work, and then the connection drops.</summary>
    internal string? LoseAnswerOf { get; set; }

    /// <summary>The next call of this method is lost on the way to the server.</summary>
    internal string? DropCallOf { get; set; }

    /// <summary>Told when a call ends, however it ends.</summary>
    internal Action<string>? AfterCall { get; set; }

    /// <summary>What the event stream fails with.</summary>
    internal Exception? EventsFailure { get; set; }

    internal string? Token => _token;

    /// <summary>Every request as it goes out.</summary>
    internal IEnumerable<string> Sent => _calls.Select(call => call.Body);

    internal Caller Caller => server.Authenticate(_token);

    internal IReadOnlyList<string> BodiesOf(string method) => [.. _calls.Where(call => call.Name == method).Select(call => call.Body)];

    internal int CountOf(string method) => _calls.Count(call => call.Name == method);

    public async Task<CoperaAccount?> SignInAsync(IBrowserLauncher browser, TimeSpan? timeout = null, CancellationToken cancellationToken = default)
    {
        await Task.Yield();
        lock (server.Gate)
        {
            var (token, account) = server.IssueGrant(Email ?? throw new SignInException(SignInError.Denied, "access_denied"));
            _token = token;
            return account;
        }
    }

    public void AdoptTokens(string accessToken, string refreshToken, TimeSpan? lifetime = null) => _token = accessToken;

    public async Task SignOutAsync(CancellationToken cancellationToken = default)
    {
        var token = _token;
        _token = null;
        if (!IsOffline)
        {
            await Task.Yield();
            lock (server.Gate)
            {
                server.SignOut(token);
            }
        }
    }

    public Task<ApiSession> GetSessionAsync(CancellationToken cancellationToken = default) => Call(null, () => server.GetSession(_token));

    public Task<ApiDevice> BindDeviceAsync(ApiBindDeviceRequest request, CancellationToken cancellationToken = default) =>
        Call(request, () => server.BindDevice(_token, request));

    public Task<IReadOnlyList<ApiDevice>> GetDevicesAsync(CancellationToken cancellationToken = default) => Call(null, () => server.GetDevices(Caller));

    public Task DeleteDeviceAsync(ObjectId deviceId, CancellationToken cancellationToken = default) =>
        Call(deviceId, () => server.DeleteDevice(Caller, deviceId));

    public Task SignOutOtherDevicesAsync(CancellationToken cancellationToken = default) => Call(null, () => server.SignOutOthers(Caller));

    public Task<ApiKeyBundle?> GetKeyBundleAsync(CancellationToken cancellationToken = default) =>
        Call(null, () => server.Users[Caller.UserId].Bundle);

    public Task<ApiKeyBundle> PutKeyBundleAsync(ApiPutKeyBundleRequest request, string proof, CancellationToken cancellationToken = default) =>
        Call(request, () => server.PutKeyBundle(Caller, request, proof));

    public Task<ApiDeviceKeys> GetDeviceKeysAsync(CancellationToken cancellationToken = default) => Call(null, () => server.GetDeviceKeys(Caller));

    public Task<ApiDeviceKeys> PutDeviceKeysAsync(
        string publicKey, ApiDeviceGrant grant, string proof, CancellationToken cancellationToken = default) =>
        Call(grant, () => server.PutDeviceKeys(Caller, publicKey, grant, proof));

    public Task PutRecoveryWrapAsync(string recoveryWrap, string proof, CancellationToken cancellationToken = default) =>
        Call(recoveryWrap, () => server.PutRecoveryWrap(Caller, recoveryWrap, proof));

    public Task<ApiIdentity> GetIdentityAsync(ObjectId userId, CancellationToken cancellationToken = default) =>
        Call(userId, () => server.GetIdentity(userId));

    public Task<ApiCreatedPairing> CreatePairingAsync(string devicePublicKey, string commitment, CancellationToken cancellationToken = default) =>
        Call(commitment, () => server.CreatePairing(Caller, devicePublicKey, commitment));

    public Task<IReadOnlyList<ApiPairingRequest>> GetOpenPairingsAsync(CancellationToken cancellationToken = default) =>
        Call(null, () => server.GetOpenPairings(Caller));

    public Task<ApiPairingRequest> GetPairingAsync(ObjectId id, CancellationToken cancellationToken = default) =>
        Call(id, () => server.GetPairing(Caller, id));

    public Task<ApiPairingRequest> RespondPairingAsync(ObjectId id, string approverPublicKey, CancellationToken cancellationToken = default) =>
        Call(approverPublicKey, () => server.RespondPairing(Caller, id, approverPublicKey));

    public Task<ApiPairingRequest> RevealPairingAsync(ObjectId id, string nonce, CancellationToken cancellationToken = default) =>
        Call(nonce, () => server.RevealPairing(Caller, id, nonce));

    public Task<ApiPairingRequest> ApprovePairingAsync(ObjectId id, string wrap, string proof, CancellationToken cancellationToken = default) =>
        Call(wrap, () => server.ApprovePairing(Caller, id, wrap, proof));

    public Task<ApiPairingRequest> DenyPairingAsync(ObjectId id, CancellationToken cancellationToken = default) =>
        Call(id, () => server.DenyPairing(Caller, id));

    public Task<IReadOnlyList<ApiVault>> GetVaultsAsync(CancellationToken cancellationToken = default) => Call(null, () => server.GetVaults(Caller));

    public Task<ApiVault> GetVaultAsync(ObjectId vaultId, CancellationToken cancellationToken = default) =>
        Call(vaultId, () => server.GetVault(Caller, vaultId));

    public Task<ApiVault> CreateVaultAsync(ApiCreateVaultRequest request, string proof, CancellationToken cancellationToken = default) =>
        Call(request, () => server.CreateVault(Caller, request, proof));

    public Task<ApiVault> RenameVaultAsync(ObjectId vaultId, string name, CancellationToken cancellationToken = default) =>
        Call(name, () => server.RenameVault(Caller, vaultId, name));

    public Task DeleteVaultAsync(ObjectId vaultId, string proof, CancellationToken cancellationToken = default) =>
        Call(vaultId, () => server.DeleteVault(Caller, vaultId, proof));

    public Task<ApiRotateVaultResponse> RotateVaultAsync(
        ObjectId vaultId, ApiRotateVaultRequest request, string proof, CancellationToken cancellationToken = default) =>
        Call(request, () => server.RotateVault(Caller, vaultId, request, proof));

    public Task<ApiVault> TransferOwnershipAsync(ObjectId vaultId, ObjectId userId, string proof, CancellationToken cancellationToken = default) =>
        Call(userId, () => server.TransferOwnership(Caller, vaultId, userId, proof));

    public Task<IReadOnlyList<ApiAccessEntry>> GetAccessAsync(ObjectId vaultId, CancellationToken cancellationToken = default) =>
        Call(vaultId, () => server.GetAccess(Caller, vaultId));

    public Task<ApiAccessEntry> PutAccessAsync(
        ObjectId vaultId, ApiPutAccessRequest request, string proof, CancellationToken cancellationToken = default) =>
        Call(request, () => server.PutAccess(Caller, vaultId, request, proof));

    public Task<ApiAccessEntry> UpdateAccessAsync(
        ObjectId vaultId, ApiPrincipalType principalType, ObjectId principalId, ApiRole role, string proof,
        CancellationToken cancellationToken = default) =>
        Call(role, () => server.UpdateAccess(Caller, vaultId, principalType, principalId, role, proof));

    public Task DeleteAccessAsync(
        ObjectId vaultId, ApiPrincipalType principalType, ObjectId principalId, CancellationToken cancellationToken = default) =>
        Call(principalId, () => server.DeleteAccess(Caller, vaultId, principalType, principalId));

    public Task<IReadOnlyList<ApiMember>> GetMembersAsync(ObjectId vaultId, CancellationToken cancellationToken = default) =>
        Call(vaultId, () => server.GetMembers(Caller, vaultId));

    public Task<ApiMember> GrantMemberAsync(
        ObjectId vaultId, ObjectId userId, ApiVaultGrant grant, string proof, CancellationToken cancellationToken = default) =>
        Call(grant, () => server.GrantMember(Caller, vaultId, userId, grant, proof));

    public Task<ApiPin> PutPinAsync(
        ObjectId vaultId, ObjectId subjectId, ApiPinKind kind, string pin, string proof, CancellationToken cancellationToken = default) =>
        Call(pin, () => server.PutPin(Caller, vaultId, subjectId, kind, pin, proof));

    public Task LeaveVaultAsync(ObjectId vaultId, CancellationToken cancellationToken = default) =>
        Call(vaultId, () => server.Leave(Caller, vaultId));

    public Task<ApiPage<ApiDirectoryMember>> GetDirectoryMembersAsync(
        string? query = null, string? cursor = null, int? limit = null, CancellationToken cancellationToken = default) =>
        Call(query, () => server.FindMembers(query, cursor, limit));

    public Task<ApiPage<ApiDirectoryTeam>> GetDirectoryTeamsAsync(
        string? query = null, string? cursor = null, int? limit = null, CancellationToken cancellationToken = default) =>
        Call(query, () => server.FindTeams(query, cursor, limit));

    public Task<ApiVerification> CreateVerificationAsync(ObjectId vaultId, ObjectId userId, CancellationToken cancellationToken = default) =>
        Call(userId, () => server.CreateVerification(Caller, vaultId, userId));

    public Task<ApiVerifications> GetVerificationsAsync(CancellationToken cancellationToken = default) =>
        Call(null, () => server.GetVerifications(Caller));

    public Task<ApiVerification> GetVerificationAsync(ObjectId id, CancellationToken cancellationToken = default) =>
        Call(id, () => server.GetVerification(Caller, id));

    public Task<ApiVerification> AcceptVerificationAsync(ObjectId id, string commitment, CancellationToken cancellationToken = default) =>
        Call(commitment, () => server.AcceptVerification(Caller, id, commitment));

    public Task<ApiVerification> RespondVerificationAsync(ObjectId id, long round, string nonce, CancellationToken cancellationToken = default) =>
        Call(nonce, () => server.RespondVerification(Caller, id, round, nonce));

    public Task<ApiVerification> RevealVerificationAsync(ObjectId id, long round, string nonce, CancellationToken cancellationToken = default) =>
        Call(nonce, () => server.RevealVerification(Caller, id, round, nonce));

    public Task<ApiVerification> ConfirmVerificationAsync(
        ObjectId id, long round, string pin, string proof, CancellationToken cancellationToken = default) =>
        Call(pin, () => server.ConfirmVerification(Caller, id, round, pin, proof));

    public Task<ApiVerification> RestartVerificationAsync(ObjectId id, CancellationToken cancellationToken = default) =>
        Call(id, () => server.RestartVerification(Caller, id));

    public Task<ApiVerification> DeclineVerificationAsync(ObjectId id, CancellationToken cancellationToken = default) =>
        Call(id, () => server.CloseVerification(Caller, id, ApiVerificationStatus.Declined));

    public Task<ApiVerification> CancelVerificationAsync(ObjectId id, CancellationToken cancellationToken = default) =>
        Call(id, () => server.CloseVerification(Caller, id, ApiVerificationStatus.Cancelled));

    public Task<ApiChanges> GetChangesAsync(ObjectId vaultId, long cursor, int? limit = null, CancellationToken cancellationToken = default) =>
        Call(cursor, () => server.GetChanges(Caller, vaultId, cursor, limit));

    public Task<ApiItemEnvelope> PutItemAsync(
        ObjectId vaultId, ItemId itemId, ApiPutItemRequest request, CancellationToken cancellationToken = default) =>
        Call(request, () => server.PutItem(Caller, vaultId, itemId, request));

    public Task<ApiItemEnvelope> DeleteItemAsync(ObjectId vaultId, ItemId itemId, long baseRev, CancellationToken cancellationToken = default) =>
        Call(baseRev, () => server.DeleteItem(Caller, vaultId, itemId, baseRev));

    public Task<ApiBatchResponse> BatchAsync(ObjectId vaultId, ApiBatchRequest request, CancellationToken cancellationToken = default) =>
        throw new NotSupportedException("The sync engine does not use it.");

    public async IAsyncEnumerable<SyncEvent> GetEventsAsync([EnumeratorCancellation] CancellationToken cancellationToken = default)
    {
        await Task.Yield();
        if (EventsFailure is not null)
        {
            throw EventsFailure;
        }

        ChannelReader<SyncEvent> events;
        lock (server.Gate)
        {
            events = server.Subscribe(Caller, () => IsOffline || IsDeaf);
        }

        await foreach (var syncEvent in events.ReadAllAsync(cancellationToken))
        {
            yield return syncEvent;
        }
    }

    private Task<bool> Call(object? body, Action work, [CallerMemberName] string name = "") => Call(
        body,
        () =>
        {
            work();
            return true;
        },
        name);

    private async Task<T> Call<T>(object? body, Func<T> work, [CallerMemberName] string name = "")
    {
        try
        {
            return await SendAsync(body, work, name);
        }
        finally
        {
            AfterCall?.Invoke(name);
        }
    }

    private async Task<T> SendAsync<T>(object? body, Func<T> work, string name)
    {
        var startedOffline = IsOffline;
        await Task.Yield();
        _calls.Enqueue((name, body is null ? "" : System.Text.Encoding.UTF8.GetString(ApiJson.Encode(body))));
        if (startedOffline || IsOffline)
        {
            throw new ApiClientException(
                ApiClientError.Transport, innerException: new HttpRequestException(HttpRequestError.ConnectionError));
        }

        if (DropCallOf == name)
        {
            DropCallOf = null;
            throw new ApiClientException(ApiClientError.Transport);
        }

        try
        {
            lock (server.Gate)
            {
                var answer = work();
                if (LoseAnswerOf != name)
                {
                    return answer;
                }

                LoseAnswerOf = null;
                throw new ApiClientException(ApiClientError.Transport);
            }
        }
        catch (ApiClientException exception) when (exception.Error == ApiClientError.NotSignedIn)
        {
            if (Interlocked.Exchange(ref _token, null) is not null)
            {
                SignedOut?.Invoke(this, EventArgs.Empty);
            }

            throw;
        }
    }
}
