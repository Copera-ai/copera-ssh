namespace CoperaSSH.Crypto;

/// <summary>Vault creation (docs/E2E.md §6.3).</summary>
public static class VaultSetup
{
    /// <summary>
    /// A new vault id (a standard ObjectId), its VK at <c>keyVersion</c> 1 and the owner's self-grant. The caller owns the key.
    /// </summary>
    public static (ObjectId VaultId, VaultKey VaultKey, VaultGrant Grant) Create(IdentityKey owner, ObjectId ownerId)
    {
        ArgumentNullException.ThrowIfNull(owner);
        var vaultId = ObjectId.NewId();
        var vaultKey = VaultKey.Generate(Protocol.MinKeyVersion);
        return (vaultId, vaultKey, VaultGrant.Create(vaultKey, vaultId, owner, ownerId, ownerId, owner.PublicKey));
    }
}

/// <summary>A remaining member and the key the granter pinned for them (the granter's own key for itself).</summary>
public sealed record RotationRecipient(ObjectId UserId, byte[] PublicKey)
{
    /// <summary>The member's key from this account's pin for them (§7.5).</summary>
    public static RotationRecipient Pinned(ObjectId userId, ReadOnlySpan<byte> pin, PinKind kind, AccountKey accountKey, ObjectId vaultId) =>
        new(userId, Pin.Open(pin, kind, accountKey, vaultId, userId));
}

/// <param name="VaultKey">The new key. The caller owns it.</param>
/// <param name="Items">Same order as the input items.</param>
/// <param name="Grants">Same order as the recipients.</param>
public sealed record RotationResult(VaultKey VaultKey, IReadOnlyList<SealedItem> Items, IReadOnlyList<VaultGrant> Grants);

/// <summary>
/// Rotation on member removal (§9.2): every live item is re-sealed from its raw padded bytes (never re-parsed, so unknown
/// kinds and fields survive) and every remaining member gets a new grant.
/// </summary>
public static class VaultRotation
{
    /// <summary>
    /// Generates the next VK at <c>current.KeyVersion + 1</c>, re-seals every live item and grants every recipient (include
    /// the granter). Fails on the first item that does not open.
    /// </summary>
    public static RotationResult Rotate(
        ObjectId vaultId, VaultKey current, IEnumerable<SealedItem> liveItems, IEnumerable<RotationRecipient> recipients,
        IdentityKey granter, ObjectId granterId)
    {
        ArgumentNullException.ThrowIfNull(current);
        var next = VaultKey.Generate(current.KeyVersion + 1);
        try
        {
            return Rotate(vaultId, current, next, liveItems, recipients, granter, granterId, testNonces: null, P256PrivateKey.Generate);
        }
        catch
        {
            next.Dispose();
            throw;
        }
    }

    internal static RotationResult Rotate(
        ObjectId vaultId, VaultKey current, VaultKey next, IEnumerable<SealedItem> liveItems, IEnumerable<RotationRecipient> recipients,
        IdentityKey granter, ObjectId granterId, Func<byte[]>? testNonces, Func<P256PrivateKey> ephemerals)
    {
        if (next.KeyVersion != current.KeyVersion + 1)
        {
            throw VaultCryptoException.InvalidInput("keyVersion must increase by one");
        }

        var oldCipher = new ItemCipher(vaultId, current);
        var newCipher = new ItemCipher(vaultId, next);
        // Lists, not lazy sequences: the nonce order of the vectors is every item, then every grant.
        List<SealedItem> items = [];
        foreach (var item in liveItems)
        {
            using var padded = oldCipher.OpenPadded(item);
            items.Add(newCipher.SealPadded(padded.Span, item.Id, testNonces?.Invoke()));
        }

        List<VaultGrant> grants = [];
        foreach (var recipient in recipients)
        {
            using var ephemeral = ephemerals();
            grants.Add(VaultGrant.Create(
                next, vaultId, granter, granterId, recipient.UserId, recipient.PublicKey, ephemeral, testNonces?.Invoke()));
        }

        return new RotationResult(next, items, grants);
    }
}
