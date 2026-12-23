using System.Text.Json;
using System.Text.Json.Serialization;

namespace CoperaSSH.Api;

/// <summary>
/// Reads an enum from its wire name; a value this version does not know becomes the enum's zero member, <c>Unknown</c>, so
/// a newer server never breaks an older app.
/// </summary>
internal abstract class LenientEnumConverter<T>(JsonNamingPolicy naming) : JsonConverter<T>
    where T : struct, Enum
{
    private readonly Dictionary<string, T> _values =
        Enum.GetValues<T>().ToDictionary(value => naming.ConvertName(value.ToString()), StringComparer.Ordinal);

    public override T Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
        reader.TokenType == JsonTokenType.String ? Parse(reader.GetString()!) : throw new JsonException("expected a string");

    public override void Write(Utf8JsonWriter writer, T value, JsonSerializerOptions options) => writer.WriteStringValue(NameOf(value));

    internal T Parse(string name) => _values.GetValueOrDefault(name);

    internal string NameOf(T value) => naming.ConvertName(value.ToString());
}

/// <summary><c>member-added</c></summary>
internal sealed class KebabEnumConverter<T>() : LenientEnumConverter<T>(JsonNamingPolicy.KebabCaseLower)
    where T : struct, Enum;

/// <summary><c>VERSION_CONFLICT</c></summary>
internal sealed class UpperSnakeEnumConverter<T>() : LenientEnumConverter<T>(JsonNamingPolicy.SnakeCaseUpper)
    where T : struct, Enum;
