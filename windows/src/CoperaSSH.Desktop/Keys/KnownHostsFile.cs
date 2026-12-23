using System.Buffers.Binary;
using System.Globalization;
using System.Text;
using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Keys;

namespace CoperaSSH.Desktop;

/// <summary>One host key of a <c>known_hosts</c> file.</summary>
public sealed record ImportedHostKey(string Host, int Port, string KeyType, string PublicKey)
{
    public KnownHost ToItem(ObjectId vaultId) =>
        new() { VaultId = vaultId, HostPattern = Host, Port = Port, KeyType = KeyType, PublicKey = PublicKey };
}

/// <summary>The entries that can be imported, and how many were left out and why.</summary>
public sealed record KnownHostsParseResult(IReadOnlyList<ImportedHostKey> Entries)
{
    /// <summary>Hashed names (<c>|1|salt|hash</c>): the host cannot be recovered.</summary>
    public int Hashed { get; init; }

    /// <summary><c>@cert-authority</c> and <c>@revoked</c> lines.</summary>
    public int Markers { get; init; }

    /// <summary>Wildcards and negations.</summary>
    public int Patterns { get; init; }

    public int Invalid { get; init; }
}

/// <summary>Reads OpenSSH <c>known_hosts</c> files for Known Hosts › Import.</summary>
public static class KnownHostsFile
{
    private const int MaxListed = 12;

    public static string DefaultPath { get; } =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".ssh", "known_hosts");

    /// <summary>With <c>~</c> for the user's folder.</summary>
    public static string DisplayPath(string path) =>
        path.Replace(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "~", StringComparison.OrdinalIgnoreCase);

    public static KnownHostsParseResult Parse(string text)
    {
        ArgumentNullException.ThrowIfNull(text);
        List<ImportedHostKey> entries = [];
        int hashed = 0, markers = 0, patterns = 0, invalid = 0;
        foreach (var line in text.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            if (line[0] == '#')
            {
                continue;
            }

            if (line[0] == '@')
            {
                markers++;
                continue;
            }

            if (line.Split([' ', '\t'], StringSplitOptions.RemoveEmptyEntries) is not [var names, var type, var key, ..] || !IsKey(type, key))
            {
                invalid++;
                continue;
            }

            foreach (var name in names.Split(',', StringSplitOptions.RemoveEmptyEntries))
            {
                if (name[0] == '|')
                {
                    hashed++;
                }
                else if (name[0] == '!' || name.Contains('*', StringComparison.Ordinal) || name.Contains('?', StringComparison.Ordinal))
                {
                    patterns++;
                }
                else if (HostAndPort(name) is var (host, port))
                {
                    entries.Add(new ImportedHostKey(host, port, type, key));
                }
                else
                {
                    invalid++;
                }
            }
        }

        return new KnownHostsParseResult([.. entries.Distinct()])
        {
            Hashed = hashed,
            Markers = markers,
            Patterns = patterns,
            Invalid = invalid,
        };
    }

    public static IReadOnlyList<ImportedHostKey> NewEntries(IReadOnlyList<ImportedHostKey> entries, IEnumerable<KnownHost> existing)
    {
        ArgumentNullException.ThrowIfNull(entries);
        var known = existing.Select(item => new ImportedHostKey(item.HostPattern, item.Port, item.KeyType, item.PublicKey)).ToHashSet();
        return [.. entries.Where(entry => !known.Contains(entry))];
    }

    /// <summary>The text of the question before the import: one line per new entry, then what is left out.</summary>
    public static string Describe(string fileName, KnownHostsParseResult result, IReadOnlyList<ImportedHostKey> added)
    {
        ArgumentNullException.ThrowIfNull(result);
        ArgumentNullException.ThrowIfNull(added);
        var text = new StringBuilder();
        if (added.Count == 0)
        {
            text.Append(CultureInfo.InvariantCulture, $"Nothing new to import from {fileName}.");
        }
        else
        {
            text.Append(CultureInfo.InvariantCulture, $"{Count(added.Count, "entry", "entries")} from {fileName} will be added to this vault:");
            foreach (var entry in added.Take(MaxListed))
            {
                var item = entry.ToItem(default);
                var fingerprint = SshFingerprint.Sha256OfBase64(entry.PublicKey) ?? "";
                var type = new KeyItem { VaultId = default, Label = "", KeyType = entry.KeyType }.TypeDisplayName;
                text.Append(CultureInfo.InvariantCulture, $"\n• {item.DisplayName}  {type}  {Short(fingerprint)}");
            }

            if (added.Count > MaxListed)
            {
                text.Append(CultureInfo.InvariantCulture, $"\n• and {added.Count - MaxListed} more");
            }
        }

        (int Count, string One, string Many)[] skipped =
        [
            (result.Entries.Count - added.Count, "already in the vault", "already in the vault"),
            (result.Hashed, "hashed host", "hashed hosts"),
            (result.Markers, "@cert-authority or @revoked line", "@cert-authority or @revoked lines"),
            (result.Patterns, "wildcard pattern", "wildcard patterns"),
            (result.Invalid, "unreadable line", "unreadable lines"),
        ];
        var reasons = skipped.Where(reason => reason.Count > 0).Select(reason => Count(reason.Count, reason.One, reason.Many)).ToList();
        if (reasons.Count > 0)
        {
            text.Append(CultureInfo.InvariantCulture, $"\nSkipped: {string.Join(", ", reasons)}.");
        }

        return text.ToString();
    }

    /// <summary><c>host</c> and <c>[host]:port</c>.</summary>
    private static (string Host, int Port)? HostAndPort(string name)
    {
        if (name[0] != '[')
        {
            return name.Contains(']', StringComparison.Ordinal) ? null : (name, EffectiveConfig.DefaultPort);
        }

        var close = name.IndexOf(']', StringComparison.Ordinal);
        if (close <= 1)
        {
            return null;
        }

        var (host, rest) = (name[1..close], name[(close + 1)..]);
        if (rest.Length == 0)
        {
            return (host, EffectiveConfig.DefaultPort);
        }

        return rest[0] == ':' && int.TryParse(rest.AsSpan(1), NumberStyles.None, CultureInfo.InvariantCulture, out var port)
            && port is >= EffectiveConfig.MinPort and <= EffectiveConfig.MaxPort
                ? (host, port)
                : null;
    }

    /// <summary>Base64 of an SSH key blob, which starts with the name of its own type.</summary>
    private static bool IsKey(string type, string base64)
    {
        var blob = new byte[base64.Length];
        if (!Convert.TryFromBase64String(base64, blob, out var length) || length < sizeof(uint))
        {
            return false;
        }

        var nameLength = BinaryPrimitives.ReadUInt32BigEndian(blob);
        return nameLength <= length - sizeof(uint)
            && Encoding.UTF8.GetString(blob, sizeof(uint), (int)nameLength) == type;
    }

    private static string Count(int count, string one, string many) => $"{count} {(count == 1 ? one : many)}";

    private static string Short(string fingerprint) => fingerprint.Length > 19 ? fingerprint[..19] + "…" : fingerprint;
}
