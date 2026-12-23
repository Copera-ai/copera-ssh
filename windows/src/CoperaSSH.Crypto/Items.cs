using System.Buffers.Binary;
using System.Security.Cryptography;

namespace CoperaSSH.Crypto;

/// <summary>
/// <c>padded = u32be(len(json)) ‖ json ‖ 0x00 × p</c>, a multiple of 64 bytes (docs/E2E.md §8.3).
/// </summary>
public static class ItemPadding
{
    public const int Block = 64;
    public const int MaxPaddedLength = 65_536;
    public const int MaxContentLength = MaxPaddedLength - LengthPrefix;

    private const int LengthPrefix = 4;

    /// <summary><c>padding</c> when the content exceeds 65,532 bytes (§2, "which code wins").</summary>
    public static SecretBytes Pad(ReadOnlySpan<byte> content)
    {
        if (content.Length > MaxContentLength)
        {
            throw new VaultCryptoException(VaultCryptoError.Padding, "item too large");
        }

        var padded = new byte[(LengthPrefix + content.Length + Block - 1) / Block * Block];
        BinaryPrimitives.WriteInt32BigEndian(padded, content.Length);
        content.CopyTo(padded.AsSpan(LengthPrefix));
        return SecretBytes.Consume(padded);
    }

    /// <summary>
    /// The content inside <paramref name="padded"/>, not a copy. Checks the length, the block multiple, the maximum and that
    /// every padding byte is zero (<c>padding</c>).
    /// </summary>
    public static ReadOnlySpan<byte> Unpad(ReadOnlySpan<byte> padded)
    {
        if (padded.Length is < LengthPrefix or > MaxPaddedLength || padded.Length % Block != 0)
        {
            throw new VaultCryptoException(VaultCryptoError.Padding);
        }

        var length = BinaryPrimitives.ReadUInt32BigEndian(padded);
        if (length > padded.Length - LengthPrefix || padded[(LengthPrefix + (int)length)..].ContainsAnyExcept((byte)0))
        {
            throw new VaultCryptoException(VaultCryptoError.Padding);
        }

        return padded.Slice(LengthPrefix, (int)length);
    }
}

/// <summary>An item blob with the metadata the envelope carries next to it (§12.5).</summary>
public sealed record SealedItem(ItemId Id, long KeyVersion, byte[] Blob);

/// <summary>
/// Seals and opens items of one vault at one <c>keyVersion</c> (§8.4):
/// <c>blob = seal(itemKey, "item", vaultId ‖ itemId, padded)</c>. The vault key stays the caller's.
/// </summary>
public sealed class ItemCipher(ObjectId vaultId, VaultKey vaultKey)
{
    public ObjectId VaultId { get; } = vaultId;

    public long KeyVersion => vaultKey.KeyVersion;

    /// <summary>Encodes, pads and seals an item. The envelope stores <c>keyVersion</c> next to the blob.</summary>
    public SealedItem Seal(ItemPlaintext item, ItemId itemId)
    {
        ArgumentNullException.ThrowIfNull(item);
        var json = item.Encode();
        using var padded = ItemPadding.Pad(json);
        CryptographicOperations.ZeroMemory(json);
        return SealPadded(padded.Span, itemId);
    }

    /// <summary>Opens and parses an item. Unknown kinds are returned, not rejected (§8.2).</summary>
    public ItemPlaintext Open(SealedItem item)
    {
        using var padded = OpenPadded(item);
        return ItemPlaintext.Parse(ItemPadding.Unpad(padded.Span));
    }

    /// <summary>
    /// Opens to the raw padded bytes, which <see cref="Open"/> validates and a rotation does not (§9.2). <c>authentication</c> for another key, vault or item id;
    /// <c>invalid-input</c> if the envelope's <c>keyVersion</c> is not this cipher's.
    /// </summary>
    public SecretBytes OpenPadded(SealedItem item)
    {
        ArgumentNullException.ThrowIfNull(item);
        if (item.KeyVersion != KeyVersion)
        {
            throw VaultCryptoException.InvalidInput("item keyVersion does not match the vault key");
        }

        return Crypto.Seal.Open(item.Blob, vaultKey.ItemKey, SealLabel.Item, Context(item.Id));
    }

    /// <summary>Seals already padded bytes, as they are: a rotation keeps also what this client cannot read (§9.2).</summary>
    internal SealedItem SealPadded(ReadOnlySpan<byte> padded, ItemId itemId, byte[]? testNonce = null) =>
        new(itemId, KeyVersion, Crypto.Seal.Protect(padded, vaultKey.ItemKey, SealLabel.Item, Context(itemId), testNonce));

    private byte[] Context(ItemId itemId) => [.. VaultId.ToByteArray(), .. itemId.ToByteArray()];
}

/// <summary>Item kinds of §8.2. Any other value is passed through untouched.</summary>
public static class ItemKind
{
    public const string Host = "host";
    public const string Group = "group";
    public const string Key = "key";
    public const string KnownHost = "knownHost";
    public const string TagList = "tagList";
}

/// <summary>
/// The whole JSON object of an item, unknown fields included, plus its kind. Immutable: an edit replaces the fields it knows
/// and keeps every other one, in place. <see cref="ToString"/> is redacted.
/// </summary>
public sealed record ItemPlaintext
{
    private const string KindField = "kind";

    /// <summary><c>kind</c> must be a string; everything else is kept as is.</summary>
    public ItemPlaintext(JsonObject json)
    {
        ArgumentNullException.ThrowIfNull(json);
        Kind = json.Present(KindField)?.AsString() ?? throw VaultCryptoException.InvalidInput("item has no kind");
        Json = json;
    }

    public JsonObject Json { get; }

    public string Kind { get; }

    /// <summary>Parses item JSON. The top level must be an object with a string <c>kind</c>.</summary>
    public static ItemPlaintext Parse(ReadOnlySpan<byte> json) =>
        JsonValue.Parse(json) is JsonObject value
            ? new ItemPlaintext(value)
            : throw VaultCryptoException.InvalidInput("item JSON is not an object");

    /// <summary>Compact UTF-8 JSON in the object's key order.</summary>
    public byte[] Encode() => Json.Encode();

    public override string ToString() => $"ItemPlaintext({Kind}, redacted)";
}
