using System.Security.Cryptography;

namespace CoperaSSH.Crypto;

/// <summary>
/// This PC's long-lived P-256 key-agreement key (docs/E2E.md §5.1). Device grants wrap the MK to its public key. The Windows
/// implementation keeps it in the TPM when there is one.
/// </summary>
public interface IDeviceKey : IDisposable
{
    /// <summary>65-byte public key.</summary>
    byte[] PublicKey { get; }

    /// <summary>
    /// <c>HKDF-SHA256(ikm = ECDH(d, peer), salt, info)</c>, 32 bytes.
    /// </summary>
    /// <remarks>
    /// The whole derivation, not the raw secret, because a hardware key may refuse to export the secret. It can still run the
    /// first half itself: HKDF-Extract is <c>HMAC-SHA256(key: salt, data: secret)</c>, the "HMAC" KDF of Windows CNG. The
    /// second half is <see cref="HKDF.Expand(HashAlgorithmName, byte[], int, byte[])"/> on that result.
    /// </remarks>
    SecretBytes DeriveKey(ReadOnlySpan<byte> peerPublicKey, ReadOnlySpan<byte> salt, ReadOnlySpan<byte> info);
}

/// <summary>A device key held in software: the fallback on a PC without a usable TPM, and the key of the tests.</summary>
public sealed class SoftwareDeviceKey : IDeviceKey
{
    private readonly P256PrivateKey _key;

    internal SoftwareDeviceKey(P256PrivateKey key) => _key = key;

    public byte[] PublicKey => _key.PublicKey;

    public static SoftwareDeviceKey Generate() => new(P256PrivateKey.Generate());

    /// <summary>From the scalar a key store saved. <c>invalid-input</c> when it is not a valid P-256 scalar.</summary>
    public static SoftwareDeviceKey FromScalar(ReadOnlySpan<byte> scalar) => new(P256PrivateKey.FromScalar(scalar));

    /// <summary>The 32-byte scalar, only for an <see cref="IKeyStore"/> that protects it at rest. Never log it.</summary>
    public SecretBytes ExportScalar() => _key.ExportScalar();

    public SecretBytes DeriveKey(ReadOnlySpan<byte> peerPublicKey, ReadOnlySpan<byte> salt, ReadOnlySpan<byte> info)
    {
        using var secret = _key.Agree(peerPublicKey);
        Span<byte> derived = stackalloc byte[Protocol.KeySize];
        HKDF.DeriveKey(HashAlgorithmName.SHA256, secret.Span, derived, salt, info);
        return SecretBytes.Consume(derived);
    }

    public void Dispose() => _key.Dispose();
}

/// <summary>What the server stores per device (§5.2): <c>{approverPublicKey: E_pub, wrap}</c>.</summary>
public sealed class DeviceGrant
{
    /// <summary>The approver's ephemeral public key <c>E_pub</c> (65 bytes).</summary>
    public required byte[] ApproverPublicKey { get; init; }

    /// <summary><c>seal(grantKey, "device-grant", deviceId, MK)</c> (61 bytes).</summary>
    public required byte[] Wrap { get; init; }

    /// <summary>
    /// A grant of the MK to a device with a fresh ephemeral key: the self-grant at setup and after the recovery path (§4.3,
    /// §5.4). Pairing approvals go through <see cref="PairingApprover"/>.
    /// </summary>
    public static DeviceGrant Create(AccountKey accountKey, ObjectId deviceId, ReadOnlySpan<byte> devicePublicKey)
    {
        using var ephemeral = P256PrivateKey.Generate();
        return Create(accountKey, deviceId, devicePublicKey, ephemeral, testNonce: null);
    }

    internal static DeviceGrant Create(
        AccountKey accountKey, ObjectId deviceId, ReadOnlySpan<byte> devicePublicKey, P256PrivateKey ephemeral, byte[]? testNonce)
    {
        ArgumentNullException.ThrowIfNull(accountKey);
        var device = P256PublicKey.Validate(devicePublicKey);
        var approver = ephemeral.PublicKey;
        using var secret = ephemeral.Agree(device);
        using var grantKey = Primitives.Hkdf(secret, Primitives.Derivation.DeviceGrant, Salt(approver, device));
        return new DeviceGrant
        {
            ApproverPublicKey = approver,
            Wrap = Seal.Protect(accountKey.Key, grantKey, SealLabel.DeviceGrant, deviceId.ToByteArray(), testNonce),
        };
    }

    /// <summary>
    /// Opens a grant with this device's key. A device that paired passes the <c>E_pub</c> it kept locally
    /// (<see cref="PairingRequester"/> does). Run <see cref="AccountKey.Verify"/> on the result before storing it.
    /// </summary>
    public static AccountKey Open(ReadOnlySpan<byte> wrap, ReadOnlySpan<byte> approverPublicKey, IDeviceKey deviceKey, ObjectId deviceId)
    {
        ArgumentNullException.ThrowIfNull(deviceKey);
        var approver = P256PublicKey.Validate(approverPublicKey);
        using var grantKey = deviceKey.DeriveKey(
            approver, Salt(approver, deviceKey.PublicKey), Primitives.Label(Primitives.Derivation.DeviceGrant));
        using var bytes = Seal.Open(wrap, grantKey, SealLabel.DeviceGrant, deviceId.ToByteArray());
        return new AccountKey(bytes.Span);
    }

    /// <summary><c>E_pub ‖ devicePub</c>.</summary>
    internal static byte[] Salt(byte[] approverPublicKey, byte[] devicePublicKey) => [.. approverPublicKey, .. devicePublicKey];
}

/// <summary>
/// The recovery-key path on a new device (§5.4): decode rk, open <c>recoveryWrap</c>, verify (§4.5) and build the self-grant
/// for <c>PUT /keys/device</c>.
/// </summary>
public static class RecoveryPath
{
    /// <summary>
    /// <c>checksum</c> or <c>invalid-input</c> is a typo; <c>authentication</c> is a wrong recovery key, or keys that do not
    /// belong to this account. The caller owns the returned keys.
    /// </summary>
    public static (AccountKey AccountKey, IdentityKey IdentityKey, DeviceGrant DeviceGrant) Recover(
        string recoveryKeyText, ServerKeyBundle bundle, ObjectId userId, ObjectId deviceId, IDeviceKey deviceKey)
    {
        ArgumentNullException.ThrowIfNull(bundle);
        ArgumentNullException.ThrowIfNull(deviceKey);
        using var recoveryKey = RecoveryKey.Parse(recoveryKeyText);
        var accountKey = recoveryKey.Unwrap(bundle.RecoveryWrap, userId);
        try
        {
            var identityKey = accountKey.Verify(bundle, userId);
            return (accountKey, identityKey, DeviceGrant.Create(accountKey, deviceId, deviceKey.PublicKey));
        }
        catch
        {
            accountKey.Dispose();
            throw;
        }
    }

    /// <summary><c>PUT /keys/recovery</c>: a new recovery key and its wrap. The old key stops working.</summary>
    public static (RecoveryKey RecoveryKey, byte[] RecoveryWrap) Rotate(AccountKey accountKey, ObjectId userId)
    {
        var recoveryKey = RecoveryKey.Generate();
        return (recoveryKey, recoveryKey.Wrap(accountKey, userId));
    }
}
