using System.Globalization;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;

namespace CoperaSSH.Updates;

/// <summary>
/// What is inside a package, whatever the zip around it looks like: a package that Velopack rebuilds from a delta has the
/// same files as the published one and other bytes.
/// </summary>
internal static class PackageContents
{
    /// <summary>
    /// The SHA-256, in lowercase hex, of one line for each file, <c>sha256 size path\n</c>, in ordinal order of the paths. An
    /// extra, missing, renamed or changed file changes it.
    /// </summary>
    /// <exception cref="UpdateRejectedException">Not a zip, or with entries that could mean two things on Windows.</exception>
    public static string Digest(Stream package)
    {
        try
        {
            using var zip = new ZipArchive(package, ZipArchiveMode.Read, leaveOpen: true);
            var files = new SortedDictionary<string, string>(StringComparer.Ordinal);
            var folders = new List<string>();
            var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase); // As Windows compares them.
            foreach (var entry in zip.Entries)
            {
                var isFolder = entry.FullName.EndsWith('/') && entry.Length == 0;
                var name = isFolder ? entry.FullName[..^1] : entry.FullName;
                if (!IsPlain(name) || !names.Add(name))
                {
                    throw new UpdateRejectedException("An entry with a duplicate or unsafe name.");
                }

                if (isFolder)
                {
                    folders.Add(entry.FullName);
                    continue;
                }

                using var content = entry.Open();
                var hash = Convert.ToHexStringLower(SHA256.HashData(content));
                files.Add(name, string.Create(CultureInfo.InvariantCulture, $"{hash} {entry.Length} {name}\n"));
            }

            // Zip tools differ in whether they list the folders of the files. Any other folder is an extra entry.
            if (!folders.All(folder => files.Keys.Any(file => file.StartsWith(folder, StringComparison.Ordinal))))
            {
                throw new UpdateRejectedException("An extra folder.");
            }

            return Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(string.Concat(files.Values))));
        }
        catch (Exception error) when (error is InvalidDataException or NotSupportedException or EndOfStreamException)
        {
            throw new UpdateRejectedException("Not a readable package.");
        }
    }

    /// <summary>Relative, with single forward slashes, and nothing that Windows reads as another name.</summary>
    private static bool IsPlain(string name) => name.Split('/').All(part =>
        part.Length > 0
        && part[^1] is not ('.' or ' ')
        && part.All(letter => letter >= ' ' && letter is not ('\\' or ':' or '*' or '?' or '"' or '<' or '>' or '|')));
}
