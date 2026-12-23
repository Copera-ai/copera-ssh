using CoperaSSH.Api;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

/// <summary>
/// From the API's base64url strings to the crypto types and back. A field that does not decode is
/// <see cref="SyncError.MalformedServerData"/> with the field's name.
/// </summary>
internal static class Codec
{
    internal static byte[] Bytes(string? text, string field) =>
        (text is null ? null : Base64Url.Decode(text)) ?? throw new SyncException(SyncError.MalformedServerData, field);

    internal static VaultGrant ToCrypto(this ApiVaultGrant grant) => new()
    {
        UserId = grant.UserId,
        KeyVersion = grant.KeyVersion,
        GranterId = grant.GranterId,
        EphemeralPublicKey = Bytes(grant.EphemeralPublicKey, "grant key"),
        Wrap = Bytes(grant.Wrap, "grant wrap"),
    };

    internal static ApiVaultGrant ToApi(this VaultGrant grant) =>
        new(grant.UserId, grant.KeyVersion, grant.GranterId, Base64Url.Encode(grant.EphemeralPublicKey), Base64Url.Encode(grant.Wrap));

    internal static DeviceGrant ToCrypto(this ApiDeviceGrant grant) => new()
    {
        ApproverPublicKey = Bytes(grant.ApproverPublicKey, "device grant key"),
        Wrap = Bytes(grant.Wrap, "device grant"),
    };

    internal static ApiDeviceGrant ToApi(this DeviceGrant grant) =>
        new(Base64Url.Encode(grant.ApproverPublicKey), Base64Url.Encode(grant.Wrap));

    internal static ServerKeyBundle ToCrypto(this ApiKeyBundle bundle) => new()
    {
        IdentityPublicKey = Bytes(bundle.IdentityPublicKey, "identity key"),
        IdentityPrivateWrap = Bytes(bundle.IdentityPrivateWrap, "identity wrap"),
        RecoveryWrap = Bytes(bundle.RecoveryWrap, "recovery wrap"),
        OwnerProofHash = Bytes(bundle.OwnerProofHash, "owner proof hash"),
    };

    internal static ApiPutKeyBundleRequest ToApi(this KeyBundleUpload upload) => new(
        Base64Url.Encode(upload.Bundle.IdentityPublicKey), Base64Url.Encode(upload.Bundle.IdentityPrivateWrap),
        Base64Url.Encode(upload.Bundle.RecoveryWrap), Base64Url.Encode(upload.Bundle.OwnerProofHash),
        Base64Url.Encode(upload.DevicePublicKey), upload.DeviceGrant.ToApi());

    /// <summary><c>null</c> for a kind this app does not know: such a pin never opens.</summary>
    internal static PinKind? ToCrypto(this ApiPinKind kind) => kind switch
    {
        ApiPinKind.Verified => PinKind.Verified,
        ApiPinKind.Tofu => PinKind.Tofu,
        _ => null,
    };
}
