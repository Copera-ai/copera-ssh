using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace CoperaSSH.Crypto;

/// <summary>
/// An item id: 16 random bytes, 22 canonical base64url chars in JSON (docs/E2E-vaults.md §8.1). Generated on the client, so
/// offline creation needs no round trip. Ordered by its bytes.
/// </summary>
[JsonConverter(typeof(ItemIdJsonConverter))]
public readonly record struct ItemId : IComparable<ItemId>
{
    public const int ByteCount = 16;

    private const int TextLength = 22;

    private readonly UInt128 _value;

    private ItemId(ReadOnlySpan<byte> bytes) => _value = BinaryPrimitives.ReadUInt128BigEndian(bytes);

    /// <summary>Strict canonical form; anything else is <c>invalid-input</c>.</summary>
    public static ItemId Parse(string text) =>
        TryParse(text, out var id) ? id : throw VaultCryptoException.InvalidInput("invalid item id");

    public static bool TryParse(string? text, out ItemId id)
    {
        id = default;
        if (text is not { Length: TextLength } || Base64Url.Decode(text) is not { Length: ByteCount } bytes)
        {
            return false;
        }

        id = new ItemId(bytes);
        return true;
    }

    public static ItemId FromBytes(ReadOnlySpan<byte> bytes) =>
        new(Primitives.ExpectLength(bytes, ByteCount, "item id"));

    public static ItemId NewId()
    {
        Span<byte> bytes = stackalloc byte[ByteCount];
        RandomNumberGenerator.Fill(bytes);
        return new ItemId(bytes);
    }

    /// <summary>The 16 raw bytes (the sealing context uses these, never the text).</summary>
    public byte[] ToByteArray()
    {
        var bytes = new byte[ByteCount];
        BinaryPrimitives.WriteUInt128BigEndian(bytes, _value);
        return bytes;
    }

    public int CompareTo(ItemId other) => _value.CompareTo(other._value);

    public static bool operator <(ItemId left, ItemId right) => left.CompareTo(right) < 0;

    public static bool operator >(ItemId left, ItemId right) => left.CompareTo(right) > 0;

    public static bool operator <=(ItemId left, ItemId right) => left.CompareTo(right) <= 0;

    public static bool operator >=(ItemId left, ItemId right) => left.CompareTo(right) >= 0;

    public override string ToString() => Base64Url.Encode(ToByteArray());
}

/// <summary>Reads and writes the canonical string; a malformed id is a <see cref="JsonException"/>.</summary>
public sealed class ItemIdJsonConverter : JsonConverter<ItemId>
{
    public override ItemId Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
        reader.TokenType == JsonTokenType.String && ItemId.TryParse(reader.GetString(), out var id)
            ? id
            : throw new JsonException("malformed item id");

    public override void Write(Utf8JsonWriter writer, ItemId value, JsonSerializerOptions options)
    {
        ArgumentNullException.ThrowIfNull(writer);
        writer.WriteStringValue(value.ToString());
    }
}
