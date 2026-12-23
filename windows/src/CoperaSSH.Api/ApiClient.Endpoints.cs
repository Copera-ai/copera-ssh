using System.Globalization;
using CoperaSSH.Crypto;

namespace CoperaSSH.Api;

// The routes, in the order of docs/api.md and docs/api-sharing.md. Ids are hex or base64url: nothing in them needs escaping.
public sealed partial class ApiClient
{
    public Task<ApiSession> GetSessionAsync(CancellationToken cancellationToken = default) =>
        GetAsync<ApiSession>("session", cancellationToken);

    public Task<ApiDevice> BindDeviceAsync(ApiBindDeviceRequest request, CancellationToken cancellationToken = default) =>
        SendAsync<ApiDevice>(Call.Json(HttpMethod.Post, "devices", request), cancellationToken);

    public Task<IReadOnlyList<ApiDevice>> GetDevicesAsync(CancellationToken cancellationToken = default) =>
        GetListAsync<ApiDevice>("devices", cancellationToken);

    public Task DeleteDeviceAsync(ObjectId deviceId, CancellationToken cancellationToken = default) =>
        SendAsync(new Call(HttpMethod.Delete, $"devices/{deviceId}"), cancellationToken);

    public Task SignOutOtherDevicesAsync(CancellationToken cancellationToken = default) =>
        SendAsync(new Call(HttpMethod.Post, "devices/sign-out-others"), cancellationToken);

    public async Task<ApiKeyBundle?> GetKeyBundleAsync(CancellationToken cancellationToken = default)
    {
        try
        {
            return await GetAsync<ApiKeyBundle>("keys/bundle", cancellationToken);
        }
        catch (ApiException exception) when (exception.Code is ApiErrorCode.NotFound or ApiErrorCode.KeysNotSetUp)
        {
            return null;
        }
    }

    public Task<ApiKeyBundle> PutKeyBundleAsync(ApiPutKeyBundleRequest request, string proof, CancellationToken cancellationToken = default) =>
        SendAsync<ApiKeyBundle>(Call.Json(HttpMethod.Put, "keys/bundle", request, proof), cancellationToken);

    public Task<ApiDeviceKeys> GetDeviceKeysAsync(CancellationToken cancellationToken = default) =>
        GetAsync<ApiDeviceKeys>("keys/device", cancellationToken);

    public Task<ApiDeviceKeys> PutDeviceKeysAsync(
        string publicKey, ApiDeviceGrant grant, string proof, CancellationToken cancellationToken = default) =>
        SendAsync<ApiDeviceKeys>(Call.Json(HttpMethod.Put, "keys/device", new PutDeviceKeysBody(publicKey, grant), proof), cancellationToken);

    public Task PutRecoveryWrapAsync(string recoveryWrap, string proof, CancellationToken cancellationToken = default) =>
        SendAsync(Call.Field(HttpMethod.Put, "keys/recovery", "recoveryWrap", recoveryWrap, proof), cancellationToken);

    public Task<ApiIdentity> GetIdentityAsync(ObjectId userId, CancellationToken cancellationToken = default) =>
        GetAsync<ApiIdentity>($"users/{userId}/identity", cancellationToken);

    public Task<ApiCreatedPairing> CreatePairingAsync(
        string devicePublicKey, string commitment, CancellationToken cancellationToken = default) =>
        SendAsync<ApiCreatedPairing>(
            Call.Json(
                HttpMethod.Post, "keys/pairing",
                new Dictionary<string, string> { ["devicePublicKey"] = devicePublicKey, ["commitment"] = commitment }),
            cancellationToken);

    public Task<IReadOnlyList<ApiPairingRequest>> GetOpenPairingsAsync(CancellationToken cancellationToken = default) =>
        GetListAsync<ApiPairingRequest>("keys/pairing?status=open", cancellationToken);

    public Task<ApiPairingRequest> GetPairingAsync(ObjectId id, CancellationToken cancellationToken = default) =>
        GetAsync<ApiPairingRequest>($"keys/pairing/{id}", cancellationToken);

    public Task<ApiPairingRequest> RespondPairingAsync(
        ObjectId id, string approverPublicKey, CancellationToken cancellationToken = default) =>
        SendAsync<ApiPairingRequest>(
            Call.Field(HttpMethod.Post, $"keys/pairing/{id}/respond", "approverPublicKey", approverPublicKey), cancellationToken);

    public Task<ApiPairingRequest> RevealPairingAsync(ObjectId id, string nonce, CancellationToken cancellationToken = default) =>
        SendAsync<ApiPairingRequest>(Call.Field(HttpMethod.Post, $"keys/pairing/{id}/reveal", "nonce", nonce), cancellationToken);

    public Task<ApiPairingRequest> ApprovePairingAsync(
        ObjectId id, string wrap, string proof, CancellationToken cancellationToken = default) =>
        SendAsync<ApiPairingRequest>(Call.Field(HttpMethod.Post, $"keys/pairing/{id}/approve", "wrap", wrap, proof), cancellationToken);

    public Task<ApiPairingRequest> DenyPairingAsync(ObjectId id, CancellationToken cancellationToken = default) =>
        PostAsync<ApiPairingRequest>($"keys/pairing/{id}/deny", cancellationToken);

    public Task<IReadOnlyList<ApiVault>> GetVaultsAsync(CancellationToken cancellationToken = default) =>
        GetListAsync<ApiVault>("vaults", cancellationToken);

    public Task<ApiVault> GetVaultAsync(ObjectId vaultId, CancellationToken cancellationToken = default) =>
        GetAsync<ApiVault>($"vaults/{vaultId}", cancellationToken);

    public Task<ApiVault> CreateVaultAsync(ApiCreateVaultRequest request, string proof, CancellationToken cancellationToken = default) =>
        SendAsync<ApiVault>(Call.Json(HttpMethod.Post, "vaults", request, proof), cancellationToken);

    public Task<ApiVault> RenameVaultAsync(ObjectId vaultId, string name, CancellationToken cancellationToken = default) =>
        SendAsync<ApiVault>(Call.Field(HttpMethod.Patch, $"vaults/{vaultId}", "name", name), cancellationToken);

    public Task DeleteVaultAsync(ObjectId vaultId, string proof, CancellationToken cancellationToken = default) =>
        SendAsync(new Call(HttpMethod.Delete, $"vaults/{vaultId}") { Proof = proof }, cancellationToken);

    public Task<ApiRotateVaultResponse> RotateVaultAsync(
        ObjectId vaultId, ApiRotateVaultRequest request, string proof, CancellationToken cancellationToken = default) =>
        SendAsync<ApiRotateVaultResponse>(Call.Json(HttpMethod.Post, $"vaults/{vaultId}/rotate", request, proof), cancellationToken);

    public Task<ApiVault> TransferOwnershipAsync(
        ObjectId vaultId, ObjectId userId, string proof, CancellationToken cancellationToken = default) =>
        SendAsync<ApiVault>(Call.Field(HttpMethod.Post, $"vaults/{vaultId}/owner", "userId", userId.ToString(), proof), cancellationToken);

    public Task<IReadOnlyList<ApiAccessEntry>> GetAccessAsync(ObjectId vaultId, CancellationToken cancellationToken = default) =>
        GetListAsync<ApiAccessEntry>($"vaults/{vaultId}/access", cancellationToken);

    public Task<ApiAccessEntry> PutAccessAsync(
        ObjectId vaultId, ApiPutAccessRequest request, string proof, CancellationToken cancellationToken = default) =>
        SendAsync<ApiAccessEntry>(Call.Json(HttpMethod.Put, $"vaults/{vaultId}/access", request, proof), cancellationToken);

    public Task<ApiAccessEntry> UpdateAccessAsync(
        ObjectId vaultId, ApiPrincipalType principalType, ObjectId principalId, ApiRole role, string proof,
        CancellationToken cancellationToken = default) =>
        SendAsync<ApiAccessEntry>(
            Call.Json(HttpMethod.Patch, AccessPath(vaultId, principalType, principalId), new RoleBody(role), proof), cancellationToken);

    public Task DeleteAccessAsync(
        ObjectId vaultId, ApiPrincipalType principalType, ObjectId principalId, CancellationToken cancellationToken = default) =>
        SendAsync(new Call(HttpMethod.Delete, AccessPath(vaultId, principalType, principalId)), cancellationToken);

    public Task<IReadOnlyList<ApiMember>> GetMembersAsync(ObjectId vaultId, CancellationToken cancellationToken = default) =>
        GetListAsync<ApiMember>($"vaults/{vaultId}/members", cancellationToken);

    public Task<ApiMember> GrantMemberAsync(
        ObjectId vaultId, ObjectId userId, ApiVaultGrant grant, string proof, CancellationToken cancellationToken = default) =>
        SendAsync<ApiMember>(
            Call.Json(HttpMethod.Post, $"vaults/{vaultId}/members/{userId}/grant", new GrantBody(grant), proof), cancellationToken);

    public Task<ApiPin> PutPinAsync(
        ObjectId vaultId, ObjectId subjectId, ApiPinKind kind, string pin, string proof, CancellationToken cancellationToken = default) =>
        SendAsync<ApiPin>(Call.Json(HttpMethod.Put, $"vaults/{vaultId}/pins/{subjectId}", new PinBody(kind, pin), proof), cancellationToken);

    public Task LeaveVaultAsync(ObjectId vaultId, CancellationToken cancellationToken = default) =>
        SendAsync(new Call(HttpMethod.Delete, $"vaults/{vaultId}/members/me"), cancellationToken);

    public Task<ApiPage<ApiDirectoryMember>> GetDirectoryMembersAsync(
        string? query = null, string? cursor = null, int? limit = null, CancellationToken cancellationToken = default) =>
        GetAsync<ApiPage<ApiDirectoryMember>>("directory/members" + PageQuery(query, cursor, limit), cancellationToken);

    public Task<ApiPage<ApiDirectoryTeam>> GetDirectoryTeamsAsync(
        string? query = null, string? cursor = null, int? limit = null, CancellationToken cancellationToken = default) =>
        GetAsync<ApiPage<ApiDirectoryTeam>>("directory/teams" + PageQuery(query, cursor, limit), cancellationToken);

    public Task<ApiVerification> CreateVerificationAsync(ObjectId vaultId, ObjectId userId, CancellationToken cancellationToken = default) =>
        SendAsync<ApiVerification>(
            Call.Field(HttpMethod.Post, $"vaults/{vaultId}/verifications", "userId", userId.ToString()), cancellationToken);

    public Task<ApiVerifications> GetVerificationsAsync(CancellationToken cancellationToken = default) =>
        GetAsync<ApiVerifications>("verifications", cancellationToken);

    public Task<ApiVerification> GetVerificationAsync(ObjectId id, CancellationToken cancellationToken = default) =>
        GetAsync<ApiVerification>($"verifications/{id}", cancellationToken);

    public Task<ApiVerification> AcceptVerificationAsync(ObjectId id, string commitment, CancellationToken cancellationToken = default) =>
        SendAsync<ApiVerification>(Call.Field(HttpMethod.Post, $"verifications/{id}/accept", "commitment", commitment), cancellationToken);

    public Task<ApiVerification> RespondVerificationAsync(
        ObjectId id, long round, string nonce, CancellationToken cancellationToken = default) =>
        SendAsync<ApiVerification>(
            Call.Json(HttpMethod.Post, $"verifications/{id}/respond", new RoundNonceBody(round, nonce)), cancellationToken);

    public Task<ApiVerification> RevealVerificationAsync(
        ObjectId id, long round, string nonce, CancellationToken cancellationToken = default) =>
        SendAsync<ApiVerification>(
            Call.Json(HttpMethod.Post, $"verifications/{id}/reveal", new RoundNonceBody(round, nonce)), cancellationToken);

    public Task<ApiVerification> ConfirmVerificationAsync(
        ObjectId id, long round, string pin, string proof, CancellationToken cancellationToken = default) =>
        SendAsync<ApiVerification>(
            Call.Json(HttpMethod.Post, $"verifications/{id}/confirm", new RoundPinBody(round, pin), proof), cancellationToken);

    public Task<ApiVerification> RestartVerificationAsync(ObjectId id, CancellationToken cancellationToken = default) =>
        PostAsync<ApiVerification>($"verifications/{id}/restart", cancellationToken);

    public Task<ApiVerification> DeclineVerificationAsync(ObjectId id, CancellationToken cancellationToken = default) =>
        PostAsync<ApiVerification>($"verifications/{id}/decline", cancellationToken);

    public Task<ApiVerification> CancelVerificationAsync(ObjectId id, CancellationToken cancellationToken = default) =>
        PostAsync<ApiVerification>($"verifications/{id}/cancel", cancellationToken);

    public Task<ApiChanges> GetChangesAsync(
        ObjectId vaultId, long cursor, int? limit = null, CancellationToken cancellationToken = default) =>
        GetAsync<ApiChanges>($"vaults/{vaultId}/changes?cursor={cursor}" + (limit is null ? "" : $"&limit={limit}"), cancellationToken);

    public Task<ApiItemEnvelope> PutItemAsync(
        ObjectId vaultId, ItemId itemId, ApiPutItemRequest request, CancellationToken cancellationToken = default) =>
        SendAsync<ApiItemEnvelope>(Call.Json(HttpMethod.Put, $"vaults/{vaultId}/items/{itemId}", request), cancellationToken);

    public Task<ApiItemEnvelope> DeleteItemAsync(
        ObjectId vaultId, ItemId itemId, long baseRev, CancellationToken cancellationToken = default) =>
        SendAsync<ApiItemEnvelope>(
            Call.Json(HttpMethod.Delete, $"vaults/{vaultId}/items/{itemId}", new BaseRevBody(baseRev)), cancellationToken);

    public Task<ApiBatchResponse> BatchAsync(ObjectId vaultId, ApiBatchRequest request, CancellationToken cancellationToken = default) =>
        SendAsync<ApiBatchResponse>(Call.Json(HttpMethod.Post, $"vaults/{vaultId}/items/batch", request), cancellationToken);

    private static string AccessPath(ObjectId vaultId, ApiPrincipalType principalType, ObjectId principalId) =>
        $"vaults/{vaultId}/access/{(principalType == ApiPrincipalType.Team ? "team" : "user")}/{principalId}";

    private static string PageQuery(string? query, string? cursor, int? limit)
    {
        (string Name, string? Value)[] fields = [("query", query), ("cursor", cursor), ("limit", limit?.ToString(CultureInfo.InvariantCulture))];
        var set = fields.Where(field => !string.IsNullOrEmpty(field.Value)).Select(field => $"{field.Name}={Uri.EscapeDataString(field.Value!)}");
        return string.Join('&', set) is { Length: > 0 } text ? "?" + text : "";
    }
}
