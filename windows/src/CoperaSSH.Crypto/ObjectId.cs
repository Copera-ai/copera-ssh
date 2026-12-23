using System.Buffers;
using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace CoperaSSH.Crypto;

/// <summary>
/// A server id (user, device, vault, request, verification): 24 lowercase hex chars in JSON, 12 raw bytes in crypto
/// contexts (docs/E2E.md §2).
/// </summary>
[JsonConverter(typeof(ObjectIdJsonConverter))]
public readonly record struct ObjectId : IComparable<ObjectId>
{
    public const int ByteCount = 12;

    private static readonly SearchValues<char> LowercaseHex = SearchValues.Create("0123456789abcdef");

    private readonly ulong _high;
    private readonly uint _low;

    private ObjectId(ReadOnlySpan<byte> bytes)
    {
        _high = BinaryPrimitives.ReadUInt64BigEndian(bytes);
        _low = BinaryPrimitives.ReadUInt32BigEndian(bytes[8..]);
    }

    /// <summary>Strict: exactly 24 <b>lowercase</b> hex chars, the canonical form. Anything else is <c>invalid-input</c>.</summary>
    public static ObjectId Parse(string text) =>
        TryParse(text, out var id) ? id : throw VaultCryptoException.InvalidInput("invalid ObjectId");

    public static bool TryParse(string? text, out ObjectId id)
    {
        id = default;
        if (text is not { Length: ByteCount * 2 } || text.AsSpan().ContainsAnyExcept(LowercaseHex))
        {
            return false;
        }

        id = new ObjectId(Convert.FromHexString(text));
        return true;
    }

    public static ObjectId FromBytes(ReadOnlySpan<byte> bytes) =>
        new(Primitives.ExpectLength(bytes, ByteCount, "ObjectId"));

    /// <summary>A standard ObjectId (§6.3, §13): 4-byte big-endian seconds, then 8 random bytes.</summary>
    public static ObjectId NewId() => NewId(DateTimeOffset.UtcNow);

    internal static ObjectId NewId(DateTimeOffset now)
    {
        Span<byte> bytes = stackalloc byte[ByteCount];
        BinaryPrimitives.WriteUInt32BigEndian(bytes, (uint)Math.Clamp(now.ToUnixTimeSeconds(), 0, uint.MaxValue));
        RandomNumberGenerator.Fill(bytes[4..]);
        return new ObjectId(bytes);
    }

    /// <summary>The 12 raw bytes.</summary>
    public byte[] ToByteArray()
    {
        var bytes = new byte[ByteCount];
        BinaryPrimitives.WriteUInt64BigEndian(bytes, _high);
        BinaryPrimitives.WriteUInt32BigEndian(bytes.AsSpan(8), _low);
        return bytes;
    }

    public int CompareTo(ObjectId other)
    {
        var high = _high.CompareTo(other._high);
        return high != 0 ? high : _low.CompareTo(other._low);
    }

    public static bool operator <(ObjectId left, ObjectId right) => left.CompareTo(right) < 0;

    public static bool operator >(ObjectId left, ObjectId right) => left.CompareTo(right) > 0;

    public static bool operator <=(ObjectId left, ObjectId right) => left.CompareTo(right) <= 0;

    public static bool operator >=(ObjectId left, ObjectId right) => left.CompareTo(right) >= 0;

    public override string ToString() => Convert.ToHexStringLower(ToByteArray());
}

/// <summary>Reads and writes the canonical string; a malformed id is a <see cref="JsonException"/>.</summary>
public sealed class ObjectIdJsonConverter : JsonConverter<ObjectId>
{
    public override ObjectId Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
        reader.TokenType == JsonTokenType.String && ObjectId.TryParse(reader.GetString(), out var id)
            ? id
            : throw new JsonException("malformed ObjectId");

    public override void Write(Utf8JsonWriter writer, ObjectId value, JsonSerializerOptions options)
    {
        ArgumentNullException.ThrowIfNull(writer);
        writer.WriteStringValue(value.ToString());
    }
}
