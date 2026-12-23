using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

/// <summary>Item documents in and out of sealed blobs, and the merge of two versions of one item.</summary>
internal static class ItemCodec
{
    internal static byte[] Seal(JsonObject document, ItemId itemId, ObjectId vaultId, VaultKey key)
    {
        try
        {
            return new ItemCipher(vaultId, key).Seal(new ItemPlaintext(document), itemId).Blob;
        }
        catch (VaultCryptoException exception) when (exception.Error == VaultCryptoError.Padding)
        {
            throw new SyncException(SyncError.ItemTooLarge, innerException: exception);
        }
    }

    internal static JsonObject Open(byte[] blob, ItemId itemId, ObjectId vaultId, VaultKey key, long keyVersion) =>
        new ItemCipher(vaultId, key).Open(new SealedItem(itemId, keyVersion, blob)).Json;

    /// <summary><c>null</c> without the key, or when the blob does not authenticate.</summary>
    internal static JsonObject? TryOpen(byte[]? blob, ItemId itemId, ObjectId vaultId, IReadOnlyDictionary<long, VaultKey> keys, long keyVersion)
    {
        if (blob is null || !keys.TryGetValue(keyVersion, out var key))
        {
            return null;
        }

        try
        {
            return Open(blob, itemId, vaultId, key, keyVersion);
        }
        catch (VaultCryptoException)
        {
            return null;
        }
    }

    /// <summary>As above, for a version that may not exist.</summary>
    internal static JsonObject? TryOpen(SealedVersion? version, ItemId itemId, ObjectId vaultId, IReadOnlyDictionary<long, VaultKey> keys) =>
        version is null ? null : TryOpen(version.Blob, itemId, vaultId, keys, version.KeyVersion);

    /// <summary>
    /// The same plaintext bytes, whatever the key and the nonce; a version that does not authenticate is the same only byte for
    /// byte.
    /// </summary>
    internal static bool SamePlaintext(
        SealedVersion left, SealedVersion right, ItemId itemId, ObjectId vaultId, IReadOnlyDictionary<long, VaultKey> keys)
    {
        if (left.Blob.AsSpan().SequenceEqual(right.Blob))
        {
            return true;
        }

        using var one = TryOpenPadded(left, itemId, vaultId, keys);
        using var other = TryOpenPadded(right, itemId, vaultId, keys);
        return one is not null && other is not null && one.ContentEquals(other);
    }

    /// <summary>The padded plaintext, not validated; <c>null</c> without the key, or when the blob does not authenticate.</summary>
    internal static SecretBytes? TryOpenPadded(SealedVersion version, ItemId itemId, ObjectId vaultId, IReadOnlyDictionary<long, VaultKey> keys)
    {
        try
        {
            return keys.TryGetValue(version.KeyVersion, out var key)
                ? new ItemCipher(vaultId, key).OpenPadded(new SealedItem(itemId, version.KeyVersion, version.Blob))
                : null;
        }
        catch (VaultCryptoException)
        {
            return null;
        }
    }

    /// <summary>Same fields with the same values, in any order.</summary>
    internal static bool SameFields(JsonObject? left, JsonObject? right) =>
        ReferenceEquals(left, right)
        || (left is not null && right is not null && left.Members.Count == right.Members.Count
            && left.Members.All(member => member.Value.Equals(right[member.Key])));

    /// <summary>
    /// docs/E2E.md §8.2, per top-level field: what the local edit changed from <paramref name="base"/> wins, everything else
    /// comes from the server. Unknown fields take part, so nothing a newer client wrote is lost.
    /// </summary>
    internal static JsonObject Merge(JsonObject? @base, JsonObject local, JsonObject remote)
    {
        @base ??= JsonObject.Empty;
        return local.Members.Concat(@base.Members).Select(member => member.Key).Distinct(StringComparer.Ordinal)
            .Where(name => !Equals(local[name], @base[name]))
            .Aggregate(remote, (merged, name) => merged.With(name, local[name]));
    }
}
