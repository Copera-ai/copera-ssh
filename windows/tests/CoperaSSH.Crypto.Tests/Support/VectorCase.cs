using System.Reflection;

namespace CoperaSSH.Crypto.Tests;

/// <summary>
/// One case of a docs/vectors file. The runner must compare every output field: <see cref="Run"/> fails on one that was never
/// read, so a new field in a vector cannot be ignored by accident.
/// </summary>
internal sealed class VectorCase
{
    private readonly JsonObject _input;
    private readonly JsonObject? _output;
    private readonly string? _error;
    private readonly HashSet<string> _comparedOutputs = [];

    private VectorCase(JsonObject json)
    {
        Name = json["name"]!.AsString()!;
        Op = json["op"]!.AsString()!;
        _input = (JsonObject)json["input"]!;
        _output = json["output"] as JsonObject;
        _error = json["error"]?.AsString();
        Assert.True(_output is null != _error is null, $"{Name} needs exactly one of output and error");
    }

    internal static string Directory { get; } = typeof(VectorCase).Assembly.GetCustomAttributes<AssemblyMetadataAttribute>()
        .Single(attribute => attribute.Key == "VectorsDirectory").Value!;

    internal string Name { get; }

    internal string Op { get; }

    internal static IReadOnlyList<VectorCase> Load(string file)
    {
        var root = (JsonObject)JsonValue.Parse(File.ReadAllBytes(Path.Combine(Directory, file + ".json")));
        Assert.Equal("termio/v1", root["spec"]!.AsString());
        Assert.Equal(file, root["file"]!.AsString());
        return [.. ((JsonArray)root["cases"]!).Values.Select(value => new VectorCase((JsonObject)value))];
    }

    /// <summary>Runs every case of a file through <paramref name="run"/>, which throws for an unknown <c>op</c>.</summary>
    internal static void RunAll(string file, Action<VectorCase> run)
    {
        var cases = Load(file);
        Assert.NotEmpty(cases);
        foreach (var vector in cases)
        {
            vector.Run(run);
        }
    }

    internal static InvalidOperationException UnknownOp(VectorCase vector) => new($"unknown op {vector.Op}");

    internal string Text(string key) => _input[key]!.AsString()!;

    internal byte[] Bytes(string key) => Convert.FromHexString(Text(key));

    internal long Number(string key) => _input[key]!.AsInteger()!.Value;

    internal ObjectId Oid(string key) => ObjectId.Parse(Text(key));

    internal IEnumerable<JsonValue> List(string key) => ((JsonArray)_input[key]!).Values;

    internal bool HasOutput(string key) => _output?[key] is not null;

    internal JsonValue Output(string key)
    {
        _comparedOutputs.Add(key);
        return _output![key]!;
    }

    internal void Expect(string key, ReadOnlySpan<byte> actual) => Assert.Equal(Output(key).AsString(), Convert.ToHexStringLower(actual));

    internal void Expect(string key, SecretBytes actual) => Expect(key, actual.Span);

    internal void Expect(string key, string actual) => Assert.Equal(Output(key).AsString(), actual);

    internal void Expect(string key, long actual) => Assert.Equal(Output(key).AsInteger(), actual);

    private void Run(Action<VectorCase> run)
    {
        try
        {
            if (_error is not null)
            {
                Fixed.Fails(_error, () => run(this));
                return;
            }

            run(this);
            Assert.Equal(_output!.Members.Select(member => member.Key).Order(), _comparedOutputs.Order());
        }
        catch (Exception exception)
        {
            throw new InvalidOperationException($"vector '{Name}' ({Op}): {exception.Message}", exception);
        }
    }
}
