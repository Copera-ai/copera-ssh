namespace CoperaSSH.Sftp;

/// <summary>
/// The names Windows accepts. Names from a server are untrusted: one with <c>\</c>, <c>:</c> or <c>..</c> could otherwise
/// leave the chosen folder, write an alternate data stream or open a device. Text rules only, the same on every system.
/// </summary>
public static class WindowsFileNames
{
    public const int MaxLength = 255;

    private const string Forbidden = "<>:\"/\\|?*";

    private static readonly HashSet<string> Devices = new(
        [
            "CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$",
            .. "0123456789¹²³".SelectMany(digit => new[] { $"COM{digit}", $"LPT{digit}" }),
        ],
        StringComparer.OrdinalIgnoreCase);

    /// <summary>Why a name typed by the user cannot be used; <c>null</c> when it can.</summary>
    public static string? GetProblem(string name)
    {
        ArgumentNullException.ThrowIfNull(name);
        return name switch
        {
            "" => "The name cannot be empty.",
            "." or ".." => $"“{name}” is not a valid name.",
            _ when name.Any(IsForbidden) => "The name cannot contain < > : \" / \\ | ? * or control characters.",
            _ when name[^1] is '.' or ' ' => "The name cannot end with a dot or a space.",
            _ when IsDevice(name) => $"“{name}” is a name reserved by Windows.",
            _ when name.Length > MaxLength => "The name is too long.",
            _ => null,
        };
    }

    /// <summary>
    /// The name with everything Windows refuses replaced by <c>_</c>. A valid name comes back unchanged. Two names can
    /// become the same one: the caller must check.
    /// </summary>
    public static string MakeSafe(string name)
    {
        ArgumentNullException.ThrowIfNull(name);
        var safe = string.Concat(name.Select(character => IsForbidden(character) ? '_' : character));
        var kept = safe.TrimEnd('.', ' ');
        safe = kept + new string('_', safe.Length - kept.Length);
        if (safe.Length == 0)
        {
            return "_";
        }

        if (IsDevice(safe))
        {
            var stem = StemLength(safe);
            safe = safe[..stem].TrimEnd(' ') + "_" + safe[stem..];
        }

        return safe.Length <= MaxLength ? safe : Shorten(safe);
    }

    private static bool IsForbidden(char character) => character < ' ' || Forbidden.Contains(character);

    /// <summary><c>CON</c> is a device with any extension: <c>con.txt</c>, <c>con.tar.gz</c>, <c>con .txt</c>.</summary>
    private static bool IsDevice(string name) => Devices.Contains(name[..StemLength(name)].TrimEnd(' '));

    private static int StemLength(string name) => name.IndexOf('.', StringComparison.Ordinal) is >= 0 and var dot ? dot : name.Length;

    private static string Shorten(string name)
    {
        var extension = FileNames.Split(name).Extension;
        extension = extension.Length > MaxLength / 2 ? "" : extension;
        var stem = name[..(MaxLength - extension.Length)];
        if (char.IsHighSurrogate(stem[^1]))
        {
            stem = stem[..^1];
        }

        return stem.TrimEnd('.', ' ') + extension;
    }
}

/// <summary>Name arithmetic that is the same on both sides.</summary>
internal static class FileNames
{
    /// <summary><c>a.tar.gz</c> gives <c>a.tar</c> and <c>.gz</c>. A dot file has no extension.</summary>
    internal static (string Stem, string Extension) Split(string name) =>
        name.LastIndexOf('.') is > 0 and var dot && dot < name.Length - 1 ? (name[..dot], name[dot..]) : (name, "");

    /// <summary><c>name 2.ext</c>, <c>name 3.ext</c> and so on, until one is free.</summary>
    internal static async Task<string> MakeUniqueAsync(string name, Func<string, Task<bool>> isTaken)
    {
        var (stem, extension) = Split(name);
        for (var number = 2; ; number++)
        {
            var suffix = $" {number}{extension}";
            var room = WindowsFileNames.MaxLength - suffix.Length;
            var candidate = (stem.Length > room ? stem[..room] : stem) + suffix;
            if (!await isTaken(candidate).ConfigureAwait(false))
            {
                return candidate;
            }
        }
    }
}
