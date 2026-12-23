using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.Json.Serialization.Metadata;

namespace CoperaSSH.Api;

/// <summary>The API's JSON. The cache of the sync engine stores server records in the same form.</summary>
public static class ApiJson
{
    public static byte[] Encode<T>(T value) => JsonSerializer.SerializeToUtf8Bytes(value, TypeInfo<T>());

    /// <summary>Unknown fields are ignored; a missing or <c>null</c> required field is a <see cref="JsonException"/>.</summary>
    public static T Decode<T>(ReadOnlySpan<byte> json) =>
        JsonSerializer.Deserialize(json, TypeInfo<T>()) ?? throw new JsonException("unexpected null");

    /// <summary><c>default</c> when it does not decode.</summary>
    public static T? TryDecode<T>(ReadOnlySpan<byte> json)
    {
        try
        {
            return JsonSerializer.Deserialize(json, TypeInfo<T>());
        }
        catch (JsonException)
        {
            return default;
        }
    }

    private static JsonTypeInfo<T> TypeInfo<T>() =>
        (JsonTypeInfo<T>?)ApiJsonContext.Default.GetTypeInfo(typeof(T))
            ?? throw new ArgumentException($"{typeof(T).Name} is not part of the API");
}

internal sealed record ItemList<T>(IReadOnlyList<T> Items);

internal sealed record PutDeviceKeysBody(string PublicKey, ApiDeviceGrant Grant);

internal sealed record RoleBody(ApiRole Role);

internal sealed record GrantBody(ApiVaultGrant Grant);

internal sealed record PinBody(ApiPinKind Kind, string Pin);

internal sealed record RoundNonceBody(long Round, string Nonce);

internal sealed record RoundPinBody(long Round, string Pin);

internal sealed record BaseRevBody(long BaseRev);

internal sealed record TokenResponse(
    [property: JsonPropertyName("access_token")] string AccessToken,
    [property: JsonPropertyName("refresh_token")] string RefreshToken,
    [property: JsonPropertyName("expires_in")] double ExpiresIn,
    [property: JsonPropertyName("token_type")] string TokenType,
    TokenResponseAccount? Account = null);

internal sealed record TokenResponseAccount(string Name, string Email, [property: JsonPropertyName("workspace_name")] string WorkspaceName);

[JsonSourceGenerationOptions(
    PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase,
    DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    RespectNullableAnnotations = true,
    RespectRequiredConstructorParameters = true)]
[JsonSerializable(typeof(Dictionary<string, string>))]
[JsonSerializable(typeof(JsonElement))]
[JsonSerializable(typeof(ApiSession))]
[JsonSerializable(typeof(ApiBindDeviceRequest))]
[JsonSerializable(typeof(ItemList<ApiDevice>))]
[JsonSerializable(typeof(ApiKeyBundle))]
[JsonSerializable(typeof(ApiPutKeyBundleRequest))]
[JsonSerializable(typeof(ApiDeviceKeys))]
[JsonSerializable(typeof(PutDeviceKeysBody))]
[JsonSerializable(typeof(ApiIdentity))]
[JsonSerializable(typeof(ApiCreatedPairing))]
[JsonSerializable(typeof(ItemList<ApiPairingRequest>))]
[JsonSerializable(typeof(ItemList<ApiVault>))]
[JsonSerializable(typeof(ApiCreateVaultRequest))]
[JsonSerializable(typeof(ItemList<ApiAccessEntry>))]
[JsonSerializable(typeof(ApiPutAccessRequest))]
[JsonSerializable(typeof(RoleBody))]
[JsonSerializable(typeof(ItemList<ApiMember>))]
[JsonSerializable(typeof(GrantBody))]
[JsonSerializable(typeof(PinBody))]
[JsonSerializable(typeof(ApiRotateVaultRequest))]
[JsonSerializable(typeof(ApiRotateVaultResponse))]
[JsonSerializable(typeof(ApiPage<ApiDirectoryMember>))]
[JsonSerializable(typeof(ApiPage<ApiDirectoryTeam>))]
[JsonSerializable(typeof(ApiVerifications))]
[JsonSerializable(typeof(RoundNonceBody))]
[JsonSerializable(typeof(RoundPinBody))]
[JsonSerializable(typeof(ApiChanges))]
[JsonSerializable(typeof(ApiPutItemRequest))]
[JsonSerializable(typeof(BaseRevBody))]
[JsonSerializable(typeof(ApiBatchRequest))]
[JsonSerializable(typeof(ApiBatchResponse))]
[JsonSerializable(typeof(SyncEvent.VaultChanged))]
[JsonSerializable(typeof(SyncEvent.MembershipChanged))]
[JsonSerializable(typeof(SyncEvent.VerificationChanged))]
[JsonSerializable(typeof(TokenResponse))]
internal sealed partial class ApiJsonContext : JsonSerializerContext;
