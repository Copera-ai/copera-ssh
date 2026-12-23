using System.Text.Json.Serialization;
using CoperaSSH.Crypto;

namespace CoperaSSH.Api;

// docs/api.md, "Keys" and "Pairing". Binary fields are canonical base64url strings.

public sealed record ApiDeviceGrant(string ApproverPublicKey, string Wrap);

public sealed record ApiKeyBundle(
    string IdentityPublicKey, string IdentityPrivateWrap, string RecoveryWrap, string OwnerProofHash, string CreatedAt);

/// <summary><c>PUT /keys/bundle</c> ✱, first setup only.</summary>
public sealed record ApiPutKeyBundleRequest(
    string IdentityPublicKey, string IdentityPrivateWrap, string RecoveryWrap, string OwnerProofHash, string DevicePublicKey,
    ApiDeviceGrant DeviceGrant);

/// <summary><c>GET /keys/device</c>: the calling device's key and grant.</summary>
public sealed record ApiDeviceKeys(ObjectId DeviceId, string? PublicKey = null, ApiDeviceGrant? Grant = null);

/// <summary><c>GET /users/:id/identity</c>.</summary>
public sealed record ApiIdentity(ObjectId UserId, string IdentityPublicKey);

/// <summary>The answer of <c>POST /keys/pairing</c>.</summary>
public sealed record ApiCreatedPairing(ObjectId Id, string ExpiresAt);

[JsonConverter(typeof(KebabEnumConverter<ApiPairingStatus>))]
public enum ApiPairingStatus
{
    Unknown,
    Pending,
    Responded,
    Revealed,
    Approved,
    Denied,
    Expired,
}

/// <summary>A new device asking another one for the account key. Also the payload of the <c>pairing</c> event.</summary>
public sealed record ApiPairingRequest(
    ObjectId Id, ObjectId DeviceId, string DeviceName, string DevicePublicKey, string Commitment, ApiPairingStatus Status, string ExpiresAt,
    ObjectId? ApproverDeviceId = null, string? ApproverPublicKey = null, string? Nonce = null, ApiDeviceGrant? Grant = null);
