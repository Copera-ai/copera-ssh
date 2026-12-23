namespace CoperaSSH.Crypto;

/// <summary>A vault key VK at one <c>keyVersion</c> (docs/E2E.md §3, §6) with its derived item key.</summary>
public sealed class VaultKey : IDisposable
{
    public VaultKey(ReadOnlySpan<byte> bytes, long keyVersion)
    {
        KeyVersion = Primitives.ExpectKeyVersion(keyVersion);
        Key = new SecretBytes(Primitives.ExpectLength(bytes, Protocol.KeySize, "vault key"));
        ItemKey = Primitives.Hkdf(Key, Primitives.Derivation.Item);
    }

    public long KeyVersion { get; }

    internal SecretBytes Key { get; }

    /// <summary><c>HKDF(VK, "item")</c>.</summary>
    internal SecretBytes ItemKey { get; }

    /// <summary>A new VK (vault creation: <c>keyVersion</c> 1; rotation: current + 1).</summary>
    public static VaultKey Generate(long keyVersion)
    {
        using var bytes = SecretBytes.Random(Protocol.KeySize);
        return new VaultKey(bytes.Span, keyVersion);
    }

    public void Dispose()
    {
        Key.Dispose();
        ItemKey.Dispose();
    }

    public override string ToString() => $"VaultKey(v{KeyVersion}, redacted)";
}

/// <summary><c>{userId, keyVersion, granterId, ephemeralPublicKey, wrap}</c> (§6.2, §12.3).</summary>
public sealed class VaultGrant
{
    public required ObjectId UserId { get; init; }

    public required long KeyVersion { get; init; }

    public required ObjectId GranterId { get; init; }

    public required byte[] EphemeralPublicKey { get; init; }

    public required byte[] Wrap { get; init; }

    /// <summary>
    /// Granter side. <paramref name="memberPublicKey"/> comes from the granter's own identity key (self-grant) or from the
    /// granter's pin for that member (§7.5), never from the server's current <c>identityPublicKey</c>.
    /// </summary>
    public static VaultGrant Create(
        VaultKey vaultKey, ObjectId vaultId, IdentityKey granter, ObjectId granterId, ObjectId memberId, ReadOnlySpan<byte> memberPublicKey)
    {
        using var ephemeral = P256PrivateKey.Generate();
        return Create(vaultKey, vaultId, granter, granterId, memberId, memberPublicKey, ephemeral, testNonce: null);
    }

    /// <summary>
    /// Opens this member's grant with the granter's key taken from the trust anchor, never from the server.
    /// <c>untrusted-granter</c> when the pin is missing or does not open, or the grant does not open with the pinned key;
    /// <c>authentication</c> for a self-grant that does not open.
    /// </summary>
    public VaultKey Open(ObjectId vaultId, IdentityKey member, ObjectId memberId, VaultTrustAnchor trustAnchor)
    {
        ArgumentNullException.ThrowIfNull(member);
        ArgumentNullException.ThrowIfNull(trustAnchor);
        if (UserId != memberId)
        {
            throw VaultCryptoException.InvalidInput("grant is for another user");
        }

        if (trustAnchor.AccountKey is not { } accountKey)
        {
            return GranterId == memberId ? OpenRaw(vaultId, member, member.PublicKey) : throw Untrusted();
        }

        if (GranterId != trustAnchor.GranterId || trustAnchor.Pin is not { } pin)
        {
            throw Untrusted();
        }

        byte[] granterPublicKey;
        try
        {
            granterPublicKey = Pin.Open(pin, trustAnchor.Kind, accountKey, vaultId, trustAnchor.GranterId);
        }
        catch (VaultCryptoException exception)
        {
            throw Untrusted(exception);
        }

        try
        {
            return OpenRaw(vaultId, member, granterPublicKey);
        }
        catch (VaultCryptoException exception) when (exception.Error == VaultCryptoError.Authentication)
        {
            throw Untrusted(exception);
        }
    }

    internal static VaultGrant Create(
        VaultKey vaultKey, ObjectId vaultId, IdentityKey granter, ObjectId granterId, ObjectId memberId, ReadOnlySpan<byte> memberPublicKey,
        P256PrivateKey ephemeral, byte[]? testNonce)
    {
        ArgumentNullException.ThrowIfNull(vaultKey);
        ArgumentNullException.ThrowIfNull(granter);
        var member = P256PublicKey.Validate(memberPublicKey);
        var ephemeralPublicKey = ephemeral.PublicKey;
        using var fromEphemeral = ephemeral.Agree(member);
        using var fromGranter = granter.PrivateKey.Agree(member);
        using var grantKey = GrantKey(fromEphemeral, fromGranter, ephemeralPublicKey, granter.PublicKey, member);
        return new VaultGrant
        {
            UserId = memberId,
            KeyVersion = vaultKey.KeyVersion,
            GranterId = granterId,
            EphemeralPublicKey = ephemeralPublicKey,
            Wrap = Seal.Protect(vaultKey.Key, grantKey, SealLabel.VaultGrant, Context(vaultId, memberId, vaultKey.KeyVersion), testNonce),
        };
    }

    /// <summary>
    /// Opens with <paramref name="granterPublicKey"/> as given. Only <see cref="Open"/>, which resolves the trust anchor, and
    /// the vectors use it.
    /// </summary>
    internal VaultKey OpenRaw(ObjectId vaultId, IdentityKey member, ReadOnlySpan<byte> granterPublicKey)
    {
        // Every input is validated before any cryptography (§2).
        var context = Context(vaultId, UserId, KeyVersion);
        var granter = P256PublicKey.Validate(granterPublicKey);
        var ephemeral = P256PublicKey.Validate(EphemeralPublicKey);
        using var fromEphemeral = member.PrivateKey.Agree(ephemeral);
        using var fromGranter = member.PrivateKey.Agree(granter);
        using var grantKey = GrantKey(fromEphemeral, fromGranter, ephemeral, granter, member.PublicKey);
        using var bytes = Seal.Open(Wrap, grantKey, SealLabel.VaultGrant, context);
        return new VaultKey(bytes.Span, KeyVersion);
    }

    /// <summary><c>vaultId ‖ userId ‖ u32be(keyVersion)</c>.</summary>
    internal static byte[] Context(ObjectId vaultId, ObjectId userId, long keyVersion) =>
        [.. vaultId.ToByteArray(), .. userId.ToByteArray(), .. Primitives.KeyVersionBytes(keyVersion)];

    /// <summary><c>ECDH(E, IK_m) ‖ ECDH(IK_g, IK_m)</c>.</summary>
    internal static SecretBytes InputKeyMaterial(SecretBytes fromEphemeral, SecretBytes fromGranter)
    {
        Span<byte> ikm = stackalloc byte[fromEphemeral.Length + fromGranter.Length];
        fromEphemeral.Span.CopyTo(ikm);
        fromGranter.Span.CopyTo(ikm[fromEphemeral.Length..]);
        return SecretBytes.Consume(ikm);
    }

    /// <summary><c>HKDF(ikm, "vault-grant", salt = E_pub ‖ IK_g_pub ‖ IK_m_pub)</c>.</summary>
    internal static SecretBytes GrantKey(
        SecretBytes fromEphemeral, SecretBytes fromGranter, byte[] ephemeralPublicKey, byte[] granterPublicKey, byte[] memberPublicKey)
    {
        using var ikm = InputKeyMaterial(fromEphemeral, fromGranter);
        byte[] salt = [.. ephemeralPublicKey, .. granterPublicKey, .. memberPublicKey];
        return Primitives.Hkdf(ikm, Primitives.Derivation.VaultGrant, salt);
    }

    private static VaultCryptoException Untrusted(Exception? innerException = null) =>
        new(VaultCryptoError.UntrustedGranter, innerException: innerException);
}

/// <summary>Where a member takes the granter's public key from (§6.2).</summary>
public sealed class VaultTrustAnchor
{
    private VaultTrustAnchor()
    {
    }

    /// <summary>Own vault: the member's own identity key.</summary>
    public static VaultTrustAnchor SelfGranted { get; } = new();

    internal byte[]? Pin { get; private init; }

    internal PinKind Kind { get; private init; }

    internal ObjectId GranterId { get; private init; }

    /// <summary><c>null</c> for <see cref="SelfGranted"/>.</summary>
    internal AccountKey? AccountKey { get; private init; }

    /// <summary>Shared vault: the member's verified pin for the vault owner (<c>null</c> when the server has none).</summary>
    public static VaultTrustAnchor OwnerPin(byte[]? pin, ObjectId ownerId, AccountKey accountKey) =>
        GranterPin(pin, PinKind.Verified, ownerId, accountKey);

    /// <summary>
    /// Shared vault: this member's own pin (of either kind) for the grant's granter, an owner or manager of the vault. The
    /// caller checks the granter's role in the member list; this layer checks that the grant names that granter and opens
    /// with the pinned key.
    /// </summary>
    public static VaultTrustAnchor GranterPin(byte[]? pin, PinKind kind, ObjectId granterId, AccountKey accountKey)
    {
        ArgumentNullException.ThrowIfNull(accountKey);
        return new VaultTrustAnchor { Pin = pin, Kind = kind, GranterId = granterId, AccountKey = accountKey };
    }
}

/// <summary>What a reader may do with a live item (§8.4).</summary>
public enum ItemReadiness
{
    /// <summary>Sealed under the grant this client holds: open it.</summary>
    Openable,

    /// <summary>
    /// Sealed under a newer <c>keyVersion</c> than the grant this client holds (a rotation it has not caught up with). Not an
    /// error: re-fetch the member record and open the new grant (§6.4) before applying the change, and do not advance the
    /// sync cursor past this item. If the server still offers only the older grant, show "Waiting for new key", read-only.
    /// </summary>
    AwaitingNewerGrant,
}

/// <summary><c>localMaxKeyVersion</c> and the stale-item rule (§6.4, §8.4).</summary>
public static class KeyVersionPolicy
{
    /// <summary>
    /// Call after a grant opened. Returns the new <c>localMaxKeyVersion</c> to persist, or fails with
    /// <c>stale-key-version</c> when the server served an older grant: do not use it and do not write to the vault.
    /// </summary>
    public static long AcceptGrant(long keyVersion, long? localMaxKeyVersion) =>
        keyVersion >= (localMaxKeyVersion ?? 0) ? keyVersion : throw Stale();

    /// <summary>A live item sealed under a <c>keyVersion</c> lower than the vault's current one is invalid.</summary>
    public static void CheckItem(long itemKeyVersion, long vaultKeyVersion)
    {
        if (itemKeyVersion < vaultKeyVersion)
        {
            throw Stale();
        }
    }

    /// <summary>
    /// Classifies a live item against the vault's current <c>keyVersion</c> and the newest grant this client opened.
    /// <c>stale-key-version</c> when the item is older than either (removed member or rolled-back server).
    /// </summary>
    public static ItemReadiness ClassifyItem(long itemKeyVersion, long vaultKeyVersion, long localMaxKeyVersion)
    {
        CheckItem(itemKeyVersion, Math.Max(vaultKeyVersion, localMaxKeyVersion));
        return itemKeyVersion > localMaxKeyVersion ? ItemReadiness.AwaitingNewerGrant : ItemReadiness.Openable;
    }

    /// <summary>Writers seal only under <c>localMaxKeyVersion</c>.</summary>
    public static void CheckWrite(VaultKey vaultKey, long localMaxKeyVersion)
    {
        ArgumentNullException.ThrowIfNull(vaultKey);
        if (vaultKey.KeyVersion != localMaxKeyVersion)
        {
            throw Stale();
        }
    }

    private static VaultCryptoException Stale() => new(VaultCryptoError.StaleKeyVersion);
}
