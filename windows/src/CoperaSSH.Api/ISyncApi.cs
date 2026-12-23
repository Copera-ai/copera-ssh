using CoperaSSH.Crypto;

namespace CoperaSSH.Api;

/// <summary>
/// The API of docs/api.md and docs/api-sharing.md. Routes marked ✱ there take <c>proof</c>:
/// <see cref="AccountKey.OwnerProofHeader"/>. Failures are <see cref="ApiException"/>, <see cref="ApiClientException"/> and
/// <see cref="SignInException"/>.
/// </summary>
public interface ISyncApi
{
    /// <summary>
    /// Copera ended the sign-in: the tokens are gone, keys and cache are not. Raised on a background thread.
    /// </summary>
    event EventHandler? SignedOut;

    bool IsSignedIn { get; }

    /// <summary>
    /// One sign-in in the browser: authorization code with PKCE and a loopback redirect. Cancel the token to give up; it also
    /// ends after <paramref name="timeout"/>, 10 minutes by default. The tokens are stored when it returns.
    /// </summary>
    Task<CoperaAccount?> SignInAsync(IBrowserLauncher browser, TimeSpan? timeout = null, CancellationToken cancellationToken = default);

    /// <summary>Stores tokens made elsewhere (automation, a local Copera).</summary>
    void AdoptTokens(string accessToken, string refreshToken, TimeSpan? lifetime = null);

    /// <summary>
    /// Removes this device and revokes the sign-in, both best effort, then forgets the tokens. Works offline.
    /// </summary>
    Task SignOutAsync(CancellationToken cancellationToken = default);

    Task<ApiSession> GetSessionAsync(CancellationToken cancellationToken = default);

    Task<ApiDevice> BindDeviceAsync(ApiBindDeviceRequest request, CancellationToken cancellationToken = default);

    Task<IReadOnlyList<ApiDevice>> GetDevicesAsync(CancellationToken cancellationToken = default);

    /// <summary>Also ends that device's sign-in.</summary>
    Task DeleteDeviceAsync(ObjectId deviceId, CancellationToken cancellationToken = default);

    /// <summary>Ends the sign-in of every other device; they keep their keys.</summary>
    Task SignOutOtherDevicesAsync(CancellationToken cancellationToken = default);

    /// <summary><c>null</c> before the first setup.</summary>
    Task<ApiKeyBundle?> GetKeyBundleAsync(CancellationToken cancellationToken = default);

    Task<ApiKeyBundle> PutKeyBundleAsync(ApiPutKeyBundleRequest request, string proof, CancellationToken cancellationToken = default);

    Task<ApiDeviceKeys> GetDeviceKeysAsync(CancellationToken cancellationToken = default);

    Task<ApiDeviceKeys> PutDeviceKeysAsync(string publicKey, ApiDeviceGrant grant, string proof, CancellationToken cancellationToken = default);

    Task PutRecoveryWrapAsync(string recoveryWrap, string proof, CancellationToken cancellationToken = default);

    Task<ApiIdentity> GetIdentityAsync(ObjectId userId, CancellationToken cancellationToken = default);

    Task<ApiCreatedPairing> CreatePairingAsync(string devicePublicKey, string commitment, CancellationToken cancellationToken = default);

    Task<IReadOnlyList<ApiPairingRequest>> GetOpenPairingsAsync(CancellationToken cancellationToken = default);

    Task<ApiPairingRequest> GetPairingAsync(ObjectId id, CancellationToken cancellationToken = default);

    Task<ApiPairingRequest> RespondPairingAsync(ObjectId id, string approverPublicKey, CancellationToken cancellationToken = default);

    Task<ApiPairingRequest> RevealPairingAsync(ObjectId id, string nonce, CancellationToken cancellationToken = default);

    Task<ApiPairingRequest> ApprovePairingAsync(ObjectId id, string wrap, string proof, CancellationToken cancellationToken = default);

    Task<ApiPairingRequest> DenyPairingAsync(ObjectId id, CancellationToken cancellationToken = default);

    Task<IReadOnlyList<ApiVault>> GetVaultsAsync(CancellationToken cancellationToken = default);

    Task<ApiVault> GetVaultAsync(ObjectId vaultId, CancellationToken cancellationToken = default);

    Task<ApiVault> CreateVaultAsync(ApiCreateVaultRequest request, string proof, CancellationToken cancellationToken = default);

    Task<ApiVault> RenameVaultAsync(ObjectId vaultId, string name, CancellationToken cancellationToken = default);

    Task DeleteVaultAsync(ObjectId vaultId, string proof, CancellationToken cancellationToken = default);

    Task<ApiRotateVaultResponse> RotateVaultAsync(
        ObjectId vaultId, ApiRotateVaultRequest request, string proof, CancellationToken cancellationToken = default);

    Task<ApiVault> TransferOwnershipAsync(ObjectId vaultId, ObjectId userId, string proof, CancellationToken cancellationToken = default);

    Task<IReadOnlyList<ApiAccessEntry>> GetAccessAsync(ObjectId vaultId, CancellationToken cancellationToken = default);

    Task<ApiAccessEntry> PutAccessAsync(
        ObjectId vaultId, ApiPutAccessRequest request, string proof, CancellationToken cancellationToken = default);

    Task<ApiAccessEntry> UpdateAccessAsync(
        ObjectId vaultId, ApiPrincipalType principalType, ObjectId principalId, ApiRole role, string proof,
        CancellationToken cancellationToken = default);

    Task DeleteAccessAsync(
        ObjectId vaultId, ApiPrincipalType principalType, ObjectId principalId, CancellationToken cancellationToken = default);

    Task<IReadOnlyList<ApiMember>> GetMembersAsync(ObjectId vaultId, CancellationToken cancellationToken = default);

    Task<ApiMember> GrantMemberAsync(
        ObjectId vaultId, ObjectId userId, ApiVaultGrant grant, string proof, CancellationToken cancellationToken = default);

    Task<ApiPin> PutPinAsync(
        ObjectId vaultId, ObjectId subjectId, ApiPinKind kind, string pin, string proof, CancellationToken cancellationToken = default);

    Task LeaveVaultAsync(ObjectId vaultId, CancellationToken cancellationToken = default);

    Task<ApiPage<ApiDirectoryMember>> GetDirectoryMembersAsync(
        string? query = null, string? cursor = null, int? limit = null, CancellationToken cancellationToken = default);

    Task<ApiPage<ApiDirectoryTeam>> GetDirectoryTeamsAsync(
        string? query = null, string? cursor = null, int? limit = null, CancellationToken cancellationToken = default);

    Task<ApiVerification> CreateVerificationAsync(ObjectId vaultId, ObjectId userId, CancellationToken cancellationToken = default);

    Task<ApiVerifications> GetVerificationsAsync(CancellationToken cancellationToken = default);

    Task<ApiVerification> GetVerificationAsync(ObjectId id, CancellationToken cancellationToken = default);

    Task<ApiVerification> AcceptVerificationAsync(ObjectId id, string commitment, CancellationToken cancellationToken = default);

    Task<ApiVerification> RespondVerificationAsync(ObjectId id, long round, string nonce, CancellationToken cancellationToken = default);

    Task<ApiVerification> RevealVerificationAsync(ObjectId id, long round, string nonce, CancellationToken cancellationToken = default);

    /// <summary>Stores the caller's <c>verified</c> pin about the other party.</summary>
    Task<ApiVerification> ConfirmVerificationAsync(
        ObjectId id, long round, string pin, string proof, CancellationToken cancellationToken = default);

    Task<ApiVerification> RestartVerificationAsync(ObjectId id, CancellationToken cancellationToken = default);

    Task<ApiVerification> DeclineVerificationAsync(ObjectId id, CancellationToken cancellationToken = default);

    Task<ApiVerification> CancelVerificationAsync(ObjectId id, CancellationToken cancellationToken = default);

    Task<ApiChanges> GetChangesAsync(ObjectId vaultId, long cursor, int? limit = null, CancellationToken cancellationToken = default);

    Task<ApiItemEnvelope> PutItemAsync(
        ObjectId vaultId, ItemId itemId, ApiPutItemRequest request, CancellationToken cancellationToken = default);

    /// <summary>Leaves a tombstone.</summary>
    Task<ApiItemEnvelope> DeleteItemAsync(ObjectId vaultId, ItemId itemId, long baseRev, CancellationToken cancellationToken = default);

    Task<ApiBatchResponse> BatchAsync(ObjectId vaultId, ApiBatchRequest request, CancellationToken cancellationToken = default);

    /// <summary>
    /// <c>/events</c>, reconnecting on its own until the caller stops reading. It ends by itself only when nobody is signed in.
    /// </summary>
    IAsyncEnumerable<SyncEvent> GetEventsAsync(CancellationToken cancellationToken = default);
}
