using System.Text.RegularExpressions;

namespace CoperaSSH.Sftp;

/// <summary>The files of this PC.</summary>
public sealed partial class LocalFileSystem : IFileSystem
{
    private readonly string _home;
    private readonly bool _windowsNames;

    public LocalFileSystem()
        : this(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), OperatingSystem.IsWindows())
    {
    }

    /// <param name="home">Where <c>~</c> leads.</param>
    /// <param name="windowsNames">The tests apply the Windows name rules on macOS too.</param>
    internal LocalFileSystem(string home, bool windowsNames) => (_home, _windowsNames) = (home, windowsNames);

    public bool IsRemote => false;

    public bool HasPermissions => !OperatingSystem.IsWindows();

    public StringComparer NameComparer => StringComparer.OrdinalIgnoreCase;

    public IReadOnlyList<string> Roots =>
        [.. DriveInfo.GetDrives().Where(drive => !OperatingSystem.IsWindows() || drive.IsReady).Select(drive => drive.Name)];

    public Task<string> GetHomeAsync(CancellationToken cancellationToken) => Task.FromResult(_home);

    public Task<string> CanonicalizeAsync(string path, CancellationToken cancellationToken) => RunAsync(path, () =>
    {
        var typed = path.Trim().Trim('"');
        typed = OperatingSystem.IsWindows() ? Environment.ExpandEnvironmentVariables(typed) : typed;
        if (typed.Length == 0 || typed == "~")
        {
            return _home;
        }

        if (typed.StartsWith("~/", StringComparison.Ordinal) || typed.StartsWith("~\\", StringComparison.Ordinal))
        {
            typed = typed[2..];
        }

        // "C:" alone would mean the current directory of that drive.
        return Path.GetFullPath(DriveOnly().IsMatch(typed) ? typed + Path.DirectorySeparatorChar : typed, _home);
    }, cancellationToken);

    public Task<IReadOnlyList<FileEntry>> ListAsync(string path, CancellationToken cancellationToken) => RunAsync(path, () =>
    {
        List<FileEntry> entries = [];
        foreach (var info in new DirectoryInfo(path).EnumerateFileSystemInfos("*", AllEntries()))
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (Describe(info) is { } entry)
            {
                entries.Add(entry);
            }
        }

        return (IReadOnlyList<FileEntry>)entries;
    }, cancellationToken);

    public Task<FileEntry?> FindAsync(string path, bool followLink, CancellationToken cancellationToken) => RunAsync(path, () =>
    {
        FileSystemInfo info = Directory.Exists(path) ? new DirectoryInfo(path) : new FileInfo(path);
        if (followLink && info.LinkTarget is not null)
        {
            info = info.ResolveLinkTarget(returnFinalTarget: true) ?? info;
        }

        return Describe(info);
    }, cancellationToken);

    public Task CreateDirectoryAsync(string path, CancellationToken cancellationToken) => RunAsync(path, () =>
    {
        if (Path.Exists(path))
        {
            throw new FileException(FileError.AlreadyExists, $"{GetName(path)} already exists");
        }

        Directory.CreateDirectory(path);
        return true;
    }, cancellationToken);

    public Task RenameAsync(FileEntry entry, string newName, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(entry);
        return RunAsync(entry.Path, () =>
        {
            var target = Join(GetParent(entry.Path), newName);
            var onlyCaseChanges = NameComparer.Equals(entry.Path, target);
            if (!onlyCaseChanges && (Path.Exists(target) || new FileInfo(target).LinkTarget is not null))
            {
                throw new FileException(FileError.AlreadyExists, $"{newName} already exists");
            }

            if (IsDirectoryItself(entry.Path))
            {
                MoveDirectory(entry.Path, target, onlyCaseChanges);
            }
            else
            {
                File.Move(entry.Path, target);
            }

            return true;
        }, cancellationToken);
    }

    public Task DeleteAsync(FileEntry entry, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(entry);
        return RunAsync(entry.Path, () =>
        {
            // Of a link only the link goes.
            if (IsDirectoryItself(entry.Path))
            {
                DeleteTree(new DirectoryInfo(entry.Path));
            }
            else
            {
                File.Delete(entry.Path);
            }

            return true;
        }, cancellationToken);
    }

    /// <summary>.NET's own recursion fails at the first junction to a folder, after half of the work.</summary>
    private static void DeleteTree(DirectoryInfo directory)
    {
        if (directory.LinkTarget is null)
        {
            foreach (var child in directory.GetFileSystemInfos())
            {
                if (child is DirectoryInfo inner)
                {
                    DeleteTree(inner);
                }
                else
                {
                    child.Delete();
                }
            }
        }

        directory.Delete(recursive: false);
    }

    public Task SetPermissionsAsync(string path, PermissionMode mode, CancellationToken cancellationToken) => RunAsync(path, () =>
    {
        if (OperatingSystem.IsWindows())
        {
            throw new FileException(FileError.Other, "Windows files have no POSIX permissions");
        }

        File.SetUnixFileMode(path, (UnixFileMode)mode.Bits);
        return true;
    }, cancellationToken);

    public Task ReadAsync(string path, Stream output, CancellationToken cancellationToken) => FileErrors.GuardAsync(path, async () =>
    {
        await using var file = new FileStream(path, new FileStreamOptions
        {
            Mode = FileMode.Open,
            Access = FileAccess.Read,
            Share = FileShare.ReadWrite | FileShare.Delete,
            Options = FileOptions.Asynchronous | FileOptions.SequentialScan,
        });
        await file.CopyToAsync(output, cancellationToken).ConfigureAwait(false);
    });

    /// <summary>
    /// Writes beside the file and then puts it in place. A cancelled copy leaves the old file as it was, and a link is
    /// replaced instead of written through.
    /// </summary>
    public Task WriteAsync(string path, Stream input, PermissionMode? permissions, CancellationToken cancellationToken) =>
        FileErrors.GuardAsync(path, async () =>
        {
            var partial = Path.Join(Path.GetDirectoryName(path), $".{Guid.NewGuid():N}.part");
            var options = new FileStreamOptions
            {
                Mode = FileMode.CreateNew,
                Access = FileAccess.Write,
                Options = FileOptions.Asynchronous,
            };
            if (!OperatingSystem.IsWindows() && permissions is { Bits: var bits })
            {
                options.UnixCreateMode = (UnixFileMode)(bits & 0b110_110_110);
            }

            try
            {
                await using (var file = new FileStream(partial, options))
                {
                    await input.CopyToAsync(file, cancellationToken).ConfigureAwait(false);
                }

                File.Move(partial, path, overwrite: true);
            }
            catch
            {
                DeleteQuietly(partial);
                throw;
            }
        });

    public Task CopyAttributesAsync(string path, FileEntry source, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(source);
        return RunAsync(path, () =>
        {
            if (source.Modified is { } modified)
            {
                // Works for a directory too.
                File.SetLastWriteTimeUtc(path, modified.UtcDateTime);
            }

            if (!OperatingSystem.IsWindows() && source.Permissions is { } mode)
            {
                File.SetUnixFileMode(path, (UnixFileMode)mode.Bits);
            }

            return true;
        }, cancellationToken);
    }

    public bool IsSameAs(IFileSystem other) => other is LocalFileSystem;

    public string Join(string directory, string name)
    {
        ArgumentNullException.ThrowIfNull(directory);
        if (GetNameProblem(name) is { } problem)
        {
            throw new FileException(FileError.InvalidName, $"{problem} ({name})");
        }

        // The rules above should be enough; this is the rule that matters, checked on the result.
        var path = Path.GetFullPath(Path.Join(directory, name));
        return NameComparer.Equals(Path.GetDirectoryName(path), Path.TrimEndingDirectorySeparator(Path.GetFullPath(directory)))
            || NameComparer.Equals(Path.GetDirectoryName(path), Path.GetFullPath(directory))
                ? path
                : throw new FileException(FileError.InvalidName, $"“{name}” would leave the folder {directory}");
    }

    public string GetParent(string path) => Path.GetDirectoryName(Path.TrimEndingDirectorySeparator(path)) ?? path;

    public string GetName(string path) =>
        Path.GetFileName(Path.TrimEndingDirectorySeparator(path)) is { Length: > 0 } name ? name : path;

    public IReadOnlyList<Breadcrumb> GetBreadcrumbs(string path)
    {
        List<Breadcrumb> crumbs = [];
        for (var current = path; ; current = GetParent(current))
        {
            crumbs.Insert(0, new Breadcrumb(GetName(current), current));
            if (GetParent(current) == current)
            {
                return crumbs;
            }
        }
    }

    public string? GetNameProblem(string name) =>
        _windowsNames ? WindowsFileNames.GetProblem(name) : RemotePath.GetNameProblem(name);

    public string MakeSafeName(string name) => _windowsNames ? WindowsFileNames.MakeSafe(name) : name;

    private static EnumerationOptions AllEntries() => new() { AttributesToSkip = 0, IgnoreInaccessible = false };

    /// <summary><c>null</c> when nothing is there; an entry can also vanish while a folder is listed.</summary>
    private static FileEntry? Describe(FileSystemInfo info)
    {
        // A placeholder of a cloud folder is a reparse point too, but no link: only links have a target.
        var link = info.LinkTarget;
        if (link is null && !info.Exists)
        {
            return null;
        }

        var isDirectory = info.Attributes.HasFlag(FileAttributes.Directory);
        return new FileEntry
        {
            Name = info.Name,
            Path = info.FullName,
            Kind = link is not null ? FileKind.Link : isDirectory ? FileKind.Directory : FileKind.File,
            Size = link is null && info is FileInfo { Exists: true } file ? file.Length : 0,
            Modified = new DateTimeOffset(info.LastWriteTimeUtc, TimeSpan.Zero),
            Permissions = OperatingSystem.IsWindows() ? null : new PermissionMode((int)info.UnixFileMode),
            LinkTarget = link,
            TargetIsDirectory = link is not null && LeadsToDirectory(info),
            IsHidden = info.Name.StartsWith('.') || (OperatingSystem.IsWindows() && info.Attributes.HasFlag(FileAttributes.Hidden)),
        };
    }

    /// <summary>Windows says that a directory link exists even when its target is gone, so the target is what counts.</summary>
    private static bool LeadsToDirectory(FileSystemInfo link)
    {
        try
        {
            return Directory.Exists(link.ResolveLinkTarget(returnFinalTarget: true)?.FullName);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            return false; // links in a circle, or a target the user may not look at
        }
    }

    /// <summary>A link to a directory counts on Windows, where it is a directory of its own kind, and not elsewhere.</summary>
    private static bool IsDirectoryItself(string path)
    {
        var info = new DirectoryInfo(path);
        return info.Exists && (OperatingSystem.IsWindows() || info.LinkTarget is null);
    }

    /// <summary>Directory.Move refuses a name that differs only in case.</summary>
    private static void MoveDirectory(string from, string to, bool onlyCaseChanges)
    {
        if (onlyCaseChanges)
        {
            var between = Path.Join(Path.GetDirectoryName(from), $".{Guid.NewGuid():N}");
            Directory.Move(from, between);
            from = between;
        }

        Directory.Move(from, to);
    }

    private static void DeleteQuietly(string path)
    {
        try
        {
            File.Delete(path);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            // The first failure is the one to report.
        }
    }

    private static Task<T> RunAsync<T>(string path, Func<T> work, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(path);
        return FileErrors.GuardAsync(path, () => Task.Run(work, cancellationToken));
    }

    [GeneratedRegex("^[A-Za-z]:$", RegexOptions.CultureInvariant)]
    private static partial Regex DriveOnly();
}
