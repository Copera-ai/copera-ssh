using System.Buffers;
using System.Globalization;
using System.Text;
using System.Text.Json;

namespace CoperaSSH.Crypto;

/// <summary>
/// An immutable JSON value that keeps object key order and numbers as written, so an item re-encodes with every unknown
/// field intact (docs/E2E.md §8.2). Compared by value. <see cref="ToString"/> is redacted: items hold passwords.
/// </summary>
public abstract record JsonValue
{
    /// <summary>Values nested this deep are refused.</summary>
    internal const int MaxDepth = 64;

    private protected JsonValue()
    {
    }

    public static JsonValue Null { get; } = new JsonNull();

    public static JsonValue From(string value) => new JsonString(value);

    public static JsonValue From(bool value) => new JsonBool(value);

    public static JsonValue From(long value) => new JsonNumber(value.ToString(CultureInfo.InvariantCulture));

    public static JsonValue From(IEnumerable<string> values) => new JsonArray(values.Select(From));

    /// <summary>
    /// Strict RFC 8259: no duplicate keys, invalid UTF-8, lone surrogates, comments, trailing commas or trailing data, and at
    /// most 64 levels. Every failure is <c>invalid-input</c>, with a message that never quotes the input.
    /// </summary>
    public static JsonValue Parse(ReadOnlySpan<byte> utf8)
    {
        try
        {
            var reader = new Utf8JsonReader(utf8, new JsonReaderOptions { MaxDepth = MaxDepth });
            reader.Read();
            var value = ReadValue(ref reader, depth: 0);
            reader.Read(); // Trailing data throws.
            return value;
        }
        catch (Exception exception) when (exception is JsonException or InvalidOperationException)
        {
            // InvalidOperationException: invalid UTF-8 or a lone surrogate in a string.
            throw VaultCryptoException.InvalidInput("malformed JSON");
        }
    }

    public string? AsString() => (this as JsonString)?.Value;

    public bool? AsBool() => (this as JsonBool)?.Value;

    /// <summary>The value when it is a JSON integer (no fraction or exponent) in range.</summary>
    public long? AsInteger() =>
        this is JsonNumber number && long.TryParse(number.Lexeme, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var value)
            ? value
            : null;

    /// <summary>
    /// Compact UTF-8 JSON (no whitespace). Strings escape <c>"</c>, <c>\</c> and control characters only; everything else is
    /// written as UTF-8.
    /// </summary>
    public byte[] Encode()
    {
        var text = new StringBuilder();
        Write(text);
        return Encoding.UTF8.GetBytes(text.ToString());
    }

    public sealed override string ToString() => "JsonValue(redacted)";

    internal abstract void Write(StringBuilder output);

    private protected static void WriteString(StringBuilder output, string value)
    {
        output.Append('"');
        foreach (var character in value)
        {
            _ = character switch
            {
                '"' => output.Append("\\\""),
                '\\' => output.Append(@"\\"),
                '\n' => output.Append(@"\n"),
                '\r' => output.Append(@"\r"),
                '\t' => output.Append(@"\t"),
                '\b' => output.Append(@"\b"),
                '\f' => output.Append(@"\f"),
                < ' ' => output.Append(CultureInfo.InvariantCulture, $"\\u{(int)character:x4}"),
                _ => output.Append(character),
            };
        }

        output.Append('"');
    }

    private static JsonValue ReadValue(ref Utf8JsonReader reader, int depth)
    {
        if (depth >= MaxDepth)
        {
            throw new JsonException();
        }

        switch (reader.TokenType)
        {
            case JsonTokenType.StartObject:
                List<KeyValuePair<string, JsonValue>> members = [];
                while (reader.Read() && reader.TokenType != JsonTokenType.EndObject)
                {
                    var name = reader.GetString()!;
                    reader.Read();
                    members.Add(new(name, ReadValue(ref reader, depth + 1)));
                }

                return JsonObject.HasDistinctKeys(members) ? new JsonObject(members) : throw new JsonException();
            case JsonTokenType.StartArray:
                List<JsonValue> values = [];
                while (reader.Read() && reader.TokenType != JsonTokenType.EndArray)
                {
                    values.Add(ReadValue(ref reader, depth + 1));
                }

                return new JsonArray(values);
            case JsonTokenType.String:
                return new JsonString(reader.GetString()!);
            case JsonTokenType.Number:
                return new JsonNumber(Encoding.ASCII.GetString(reader.ValueSpan));
            case JsonTokenType.True or JsonTokenType.False:
                return new JsonBool(reader.GetBoolean());
            case JsonTokenType.Null:
                return Null;
            default:
                throw new JsonException();
        }
    }
}

public sealed record JsonNull : JsonValue
{
    internal JsonNull()
    {
    }

    internal override void Write(StringBuilder output) => output.Append("null");
}

public sealed record JsonBool(bool Value) : JsonValue
{
    internal override void Write(StringBuilder output) => output.Append(Value ? "true" : "false");
}

/// <summary>A number as written, so one this client does not understand survives a round trip.</summary>
public sealed record JsonNumber : JsonValue
{
    internal JsonNumber(string lexeme) => Lexeme = lexeme;

    public string Lexeme { get; }

    internal override void Write(StringBuilder output) => output.Append(Lexeme);
}

public sealed record JsonString(string Value) : JsonValue
{
    internal override void Write(StringBuilder output) => WriteString(output, Value);
}

public sealed record JsonArray : JsonValue
{
    private readonly JsonValue[] _values;

    public JsonArray(IEnumerable<JsonValue> values) => _values = [.. values];

    public IReadOnlyList<JsonValue> Values => _values;

    public bool Equals(JsonArray? other) => other is not null && _values.SequenceEqual(other._values);

    public override int GetHashCode() => _values.Length;

    internal override void Write(StringBuilder output)
    {
        output.Append('[');
        for (var index = 0; index < _values.Length; index++)
        {
            output.Append(index > 0 ? "," : "");
            _values[index].Write(output);
        }

        output.Append(']');
    }
}

/// <summary>A JSON object with its keys in insertion order.</summary>
public sealed record JsonObject : JsonValue
{
    private readonly KeyValuePair<string, JsonValue>[] _members;

    /// <summary>The keys must be distinct.</summary>
    internal JsonObject(IEnumerable<KeyValuePair<string, JsonValue>> members) => _members = [.. members];

    public static JsonObject Empty { get; } = new([]);

    /// <summary>An object with these members, in order.</summary>
    /// <exception cref="ArgumentException">Two members have the same key.</exception>
    public static JsonObject Create(IEnumerable<KeyValuePair<string, JsonValue>> members)
    {
        var json = new JsonObject(members);
        return HasDistinctKeys(json._members) ? json : throw new ArgumentException("duplicate key", nameof(members));
    }

    internal static bool HasDistinctKeys(IReadOnlyCollection<KeyValuePair<string, JsonValue>> members) =>
        members.DistinctBy(member => member.Key, StringComparer.Ordinal).Count() == members.Count;

    public IReadOnlyList<KeyValuePair<string, JsonValue>> Members => _members;

    /// <summary>The stored value, <see cref="JsonNull"/> included; <c>null</c> when the key is absent.</summary>
    public JsonValue? this[string key] => Array.Find(_members, member => member.Key == key).Value;

    /// <summary>The value with a JSON <c>null</c> read as absent (§8.2).</summary>
    public JsonValue? Present(string key) => this[key] is { } value and not JsonNull ? value : null;

    /// <summary>
    /// A copy with the key set: replaced in place, appended at the end when new, removed when <paramref name="value"/> is
    /// <c>null</c> (writers omit unset fields).
    /// </summary>
    public JsonObject With(string key, JsonValue? value)
    {
        var index = Array.FindIndex(_members, member => member.Key == key);
        if (value is null)
        {
            return index < 0 ? this : new JsonObject(_members.Where(member => member.Key != key));
        }

        KeyValuePair<string, JsonValue> entry = new(key, value);
        return new JsonObject(index < 0 ? [.. _members, entry] : _members.Select((member, position) => position == index ? entry : member));
    }

    /// <summary>Same members in the same order.</summary>
    public bool Equals(JsonObject? other) => other is not null && _members.SequenceEqual(other._members);

    public override int GetHashCode() => _members.Length;

    internal override void Write(StringBuilder output)
    {
        output.Append('{');
        for (var index = 0; index < _members.Length; index++)
        {
            output.Append(index > 0 ? "," : "");
            WriteString(output, _members[index].Key);
            output.Append(':');
            _members[index].Value.Write(output);
        }

        output.Append('}');
    }
}
