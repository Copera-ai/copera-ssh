using System.Reflection;
using System.Text.RegularExpressions;

namespace CoperaSSH.Sync.Tests;

/// <summary>What docs/api.md and docs/api-sharing.md say, read from their tables and blocks.</summary>
internal static partial class ApiDocuments
{
    private static readonly string Text = string.Join('\n', new[] { "api.md", "api-sharing.md" }.Select(name => File.ReadAllText(Path.Combine(Folder(), name))))
        .ReplaceLineEndings("\n");

    /// <summary><c>GET /vaults/:id</c>, with whether it is a ✱ route.</summary>
    internal static IReadOnlyDictionary<string, bool> Routes { get; } =
        RoutePattern().Matches(Text).ToDictionary(match => $"{match.Groups[1].Value} {match.Groups[2].Value}", match => match.Groups[3].Success);

    /// <summary>Every error code, with its status.</summary>
    internal static IReadOnlyDictionary<string, int> Errors { get; } =
        ErrorPattern().Matches(Text).ToDictionary(match => match.Groups[1].Value, match => int.Parse(match.Groups[2].Value, null));

    /// <summary>The field names below each <c>// Name</c> of a code block.</summary>
    internal static IReadOnlyDictionary<string, IReadOnlySet<string>> Shapes { get; } = BlockPattern().Matches(Text)
        .SelectMany(block => ShapePattern().Matches(block.Groups[1].Value))
        .ToDictionary(
            match => match.Groups[1].Value,
            match => (IReadOnlySet<string>)FieldPattern().Matches(match.Groups[2].Value).Select(field => field.Groups[1].Value).ToHashSet());

    private static string Folder() => typeof(ApiDocuments).Assembly.GetCustomAttributes<AssemblyMetadataAttribute>()
        .Single(attribute => attribute.Key == "DocumentsDirectory").Value!;

    [GeneratedRegex(@"^\| (GET|POST|PUT|PATCH|DELETE) \| `(/[^`?]*)[^`]*`( ✱)?", RegexOptions.Multiline)]
    private static partial Regex RoutePattern();

    [GeneratedRegex(@"^\| `([A-Z_]+)` \| (\d{3}) \|", RegexOptions.Multiline)]
    private static partial Regex ErrorPattern();

    [GeneratedRegex(@"^```jsonc\n(.*?)^```", RegexOptions.Multiline | RegexOptions.Singleline)]
    private static partial Regex BlockPattern();

    [GeneratedRegex(@"^// (\w+)([^\n]*\n.*?)(?=^// |\z)", RegexOptions.Multiline | RegexOptions.Singleline)]
    private static partial Regex ShapePattern();

    [GeneratedRegex(@"""(\w+)"":")]
    private static partial Regex FieldPattern();
}
