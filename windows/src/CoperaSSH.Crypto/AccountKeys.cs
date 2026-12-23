using System.Security.Cryptography;

namespace CoperaSSH.Crypto;

/// <summary>
/// The account key MK (256 bits, one per account) and its HKDF subkeys (docs/E2E.md §3). Dispose it on sign-out.
/// </summary>
public sealed class AccountKey : IDisposable
{
    private readonly byte[] _ownerProof;

    public AccountKey(ReadOnlySpan<byte> bytes)
    {
        Key = new SecretBytes(Primitives.ExpectLength(bytes, Protocol.KeySize, "account key"));
        WrapKey = Primitives.Hkdf(Key, Primitives.Derivation.Wrap);
        using var proof = Primitives.Hkdf(Key, Primitives.Derivation.OwnerProof);
        _ownerProof = proof.Span.ToArray();
    }

    /// <summary><c>SHA-256(ownerProof)</c>: what the server stores.</summary>
    public byte[] OwnerProofHash => SHA256.HashData(_ownerProof);

    /// <summary>
    /// Value of the <c>X-Key-Proof</c> header: base64url of <c>HKDF(MK, "owner-proof")</c>. A credential: never log it.
    /// </summary>
    public string OwnerProofHeader => Base64Url.Encode(_ownerProof);

    /// <summary>The raw MK, for sealing and the key store.</summary>
    internal SecretBytes Key { get; }

    /// <summary><c>HKDF(MK, "wrap")</c>: seals the identity private key and the member pins.</summary>
    internal SecretBytes WrapKey { get; }

    internal ReadOnlySpan<byte> OwnerProof => _ownerProof;

    public static AccountKey Generate()
    {
        using var bytes = SecretBytes.Random(Protocol.KeySize);
        return new AccountKey(bytes.Span);
    }

    /// <summary>A copy of the raw MK, only for an <see cref="IKeyStore"/> implementation. Never log it.</summary>
    public SecretBytes Export() => Key.Copy();

    /// <summary>
    /// §4.5: verifies a freshly unwrapped MK against the server bundle and opens the identity key. A failure means the keys
    /// do not belong to this account (<c>authentication</c>): discard the MK and store nothing.
    /// </summary>
    public IdentityKey Verify(ServerKeyBundle bundle, ObjectId userId)
    {
        ArgumentNullException.ThrowIfNull(bundle);
        if (!CryptographicOperations.FixedTimeEquals(OwnerProofHash, bundle.OwnerProofHash))
        {
            throw new VaultCryptoException(VaultCryptoError.Authentication);
        }

        var identity = IdentityKey.Unwrap(bundle.IdentityPrivateWrap, this, userId);
        if (!CryptographicOperations.FixedTimeEquals(identity.PublicKey, bundle.IdentityPublicKey))
        {
            identity.Dispose();
            throw new VaultCryptoException(VaultCryptoError.Authentication);
        }

        return identity;
    }

    public void Dispose()
    {
        Key.Dispose();
        WrapKey.Dispose();
        CryptographicOperations.ZeroMemory(_ownerProof);
    }

    public override string ToString() => "AccountKey(redacted)";
}

/// <summary>
/// The account identity key IK (software P-256, §3). Its public half is on the server; the scalar is sealed under the wrap
/// key and lives in memory only.
/// </summary>
public sealed class IdentityKey : IDisposable
{
    internal IdentityKey(P256PrivateKey privateKey) => PrivateKey = privateKey;

    /// <summary>65-byte public key (<c>identityPublicKey</c>).</summary>
    public byte[] PublicKey => PrivateKey.PublicKey;

    internal P256PrivateKey PrivateKey { get; }

    public static IdentityKey Generate() => new(P256PrivateKey.Generate());

    /// <summary>Opens <c>identityPrivateWrap</c>.</summary>
    public static IdentityKey Unwrap(ReadOnlySpan<byte> wrap, AccountKey accountKey, ObjectId userId)
    {
        ArgumentNullException.ThrowIfNull(accountKey);
        using var scalar = Seal.Open(wrap, accountKey.WrapKey, SealLabel.IdentityPrivate, userId.ToByteArray());
        return new IdentityKey(P256PrivateKey.FromScalar(scalar.Span));
    }

    /// <summary><c>identityPrivateWrap = seal(wrapKey, "identity-private", userId, d)</c> (61 bytes).</summary>
    public byte[] Wrap(AccountKey accountKey, ObjectId userId) => Wrap(accountKey, userId, testNonce: null);

    internal byte[] Wrap(AccountKey accountKey, ObjectId userId, byte[]? testNonce)
    {
        ArgumentNullException.ThrowIfNull(accountKey);
        using var scalar = PrivateKey.ExportScalar();
        return Seal.Protect(scalar, accountKey.WrapKey, SealLabel.IdentityPrivate, userId.ToByteArray(), testNonce);
    }

    public void Dispose() => PrivateKey.Dispose();

    public override string ToString() => $"IdentityKey(public: {Base64Url.Encode(PublicKey)})";
}

/// <summary><c>GET /keys/bundle</c> (§12.1), binary fields decoded from base64url by the caller.</summary>
public sealed class ServerKeyBundle
{
    public required byte[] IdentityPublicKey { get; init; }

    public required byte[] IdentityPrivateWrap { get; init; }

    public required byte[] RecoveryWrap { get; init; }

    public required byte[] OwnerProofHash { get; init; }
}

/// <summary><c>PUT /keys/bundle</c> body (§4.3, §12.1): the server bundle plus this device's key and grant.</summary>
public sealed class KeyBundleUpload
{
    public required ServerKeyBundle Bundle { get; init; }

    public required byte[] DevicePublicKey { get; init; }

    public required DeviceGrant DeviceGrant { get; init; }
}

/// <summary>
/// Account setup on the first device (§4.3). Holds every new secret in memory: show <see cref="RecoveryKey"/> once and store
/// <see cref="AccountKey"/> after the upload succeeds. The caller owns the three keys.
/// </summary>
public sealed class AccountSetup
{
    /// <summary>How many of the 13 recovery key groups the user re-types.</summary>
    public const int ConfirmationGroupCount = 4;

    private AccountSetup(AccountKey accountKey, RecoveryKey recoveryKey, IdentityKey identityKey, KeyBundleUpload upload)
    {
        AccountKey = accountKey;
        RecoveryKey = recoveryKey;
        IdentityKey = identityKey;
        Upload = upload;
    }

    public AccountKey AccountKey { get; }

    public RecoveryKey RecoveryKey { get; }

    public IdentityKey IdentityKey { get; }

    /// <summary>Body of <c>PUT /keys/bundle</c>; send it with <see cref="Crypto.AccountKey.OwnerProofHeader"/>.</summary>
    public KeyBundleUpload Upload { get; }

    /// <summary>Steps 1–3: generates MK, rk and IK and seals them for the user, with a self-grant to <paramref name="deviceKey"/>.</summary>
    public static AccountSetup Create(ObjectId userId, ObjectId deviceId, IDeviceKey deviceKey)
    {
        ArgumentNullException.ThrowIfNull(deviceKey);
        var accountKey = AccountKey.Generate();
        var recoveryKey = RecoveryKey.Generate();
        var identityKey = IdentityKey.Generate();
        var upload = new KeyBundleUpload
        {
            Bundle = new ServerKeyBundle
            {
                IdentityPublicKey = identityKey.PublicKey,
                IdentityPrivateWrap = identityKey.Wrap(accountKey, userId),
                RecoveryWrap = recoveryKey.Wrap(accountKey, userId),
                OwnerProofHash = accountKey.OwnerProofHash,
            },
            DevicePublicKey = deviceKey.PublicKey,
            DeviceGrant = DeviceGrant.Create(accountKey, deviceId, deviceKey.PublicKey),
        };
        return new AccountSetup(accountKey, recoveryKey, identityKey, upload);
    }

    /// <summary>Step 4: the 4 distinct group indexes (0…12, ascending) the user must re-type.</summary>
    public static IReadOnlyList<int> ConfirmationGroups()
    {
        var groups = Enumerable.Range(0, RecoveryKey.GroupCount).ToArray();
        RandomNumberGenerator.Shuffle(groups.AsSpan());
        return [.. groups.Take(ConfirmationGroupCount).Order()];
    }
}
