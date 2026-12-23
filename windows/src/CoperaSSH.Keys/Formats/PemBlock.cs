using System.Text;

namespace CoperaSSH.Keys;

/// <summary>
/// One <c>-----BEGIN label-----</c> block (RFC 7468), with the RFC 1421 headers of old encrypted keys. .NET's
/// <c>PemEncoding</c> does not read those headers.
/// </summary>
internal sealed record PemBlock(string Label, IReadOnlyDictionary<string, string> Headers, byte[] Body)
{
    private const string Begin = "-----BEGIN ";
    private const string Dashes = "-----";

    /// <summary>Every block of the text, in order. Text around the blocks is ignored.</summary>
    internal static List<PemBlock> ReadAll(string text)
    {
        List<PemBlock> blocks = [];
        var lines = text.Split('\n', '\r').Select(line => line.Trim()).ToList();
        for (var index = 0; index < lines.Count; index++)
        {
            var line = lines[index];
            if (!line.StartsWith(Begin, StringComparison.Ordinal) || !line.EndsWith(Dashes, StringComparison.Ordinal)
                || line.Length < Begin.Length + Dashes.Length)
            {
                continue;
            }

            var label = line[Begin.Length..^Dashes.Length];
            var end = lines.IndexOf($"-----END {label}-----", index + 1);
            if (end < 0)
            {
                throw new SshKeyException(SshKeyError.InvalidFormat, $"missing -----END {label}----- line");
            }

            blocks.Add(Read(label, lines[(index + 1)..end]));
            index = end;
        }

        return blocks;
    }

    internal static string Write(string label, ReadOnlySpan<byte> body, int lineLength)
    {
        var text = new StringBuilder().Append(Begin).Append(label).Append(Dashes).Append('\n');
        foreach (var line in Convert.ToBase64String(body).Chunk(lineLength))
        {
            text.Append(line).Append('\n');
        }

        return text.Append("-----END ").Append(label).Append(Dashes).Append('\n').ToString();
    }

    private static PemBlock Read(string label, List<string> lines)
    {
        // Header lines come first; base64 never has a colon.
        var headers = lines.TakeWhile(line => line.Contains(':', StringComparison.Ordinal))
            .Select(line => line.Split(':', 2)).ToLookup(parts => parts[0], parts => parts[1].Trim());
        var count = headers.Sum(header => header.Count());
        return KeyText.TryBase64(string.Concat(lines.Skip(count)), out var body) && body.Length > 0
            ? new PemBlock(label, headers.ToDictionary(header => header.Key, header => header.Last()), body)
            : throw new SshKeyException(SshKeyError.InvalidFormat, $"bad base64 in {label} block");
    }
}
