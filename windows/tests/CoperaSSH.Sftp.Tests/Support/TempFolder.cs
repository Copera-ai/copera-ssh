namespace CoperaSSH.Sftp.Tests;

/// <summary>An empty folder that goes away with the test.</summary>
public sealed class TempFolder : IDisposable
{
    public TempFolder() => Directory.CreateDirectory(Path);

    /// <summary>Resolved, as the temporary folder is behind a link on macOS.</summary>
    public string Path { get; } = System.IO.Path.Join(
        OperatingSystem.IsMacOS() ? "/private" + System.IO.Path.GetTempPath() : System.IO.Path.GetTempPath(),
        $"copera-sftp-{Guid.NewGuid():N}");

    public void Dispose()
    {
        // .NET's recursion removes a junction but then reports a failure.
        foreach (var link in new DirectoryInfo(Path).GetDirectories("*", new EnumerationOptions { RecurseSubdirectories = true, AttributesToSkip = 0 })
            .Where(folder => folder.LinkTarget is not null))
        {
            link.Delete();
        }

        Directory.Delete(Path, recursive: true);
    }

    internal string this[string relativePath] => System.IO.Path.Join(Path, relativePath);

    internal string Write(string relativePath, string text)
    {
        var path = this[relativePath];
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(path)!);
        File.WriteAllText(path, text);
        return path;
    }

    internal string Read(string relativePath) => File.ReadAllText(this[relativePath]);

    /// <summary>Everything below the folder, as sorted relative paths with <c>/</c>.</summary>
    internal string[] Everything() =>
    [
        .. Directory.EnumerateFileSystemEntries(Path, "*", new EnumerationOptions { RecurseSubdirectories = true, AttributesToSkip = 0 })
            .Select(path => System.IO.Path.GetRelativePath(Path, path).Replace('\\', '/')).Order(StringComparer.Ordinal),
    ];
}
