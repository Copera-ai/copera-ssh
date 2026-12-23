using System.Text;

namespace CoperaSSH.Sftp.Tests;

/// <summary>A server in memory. It accepts any name, also ones no honest server would send.</summary>
internal sealed class MemoryServer : IFileSystem
{
    private readonly Lock _lock = new();
    private readonly SortedDictionary<string, FileEntry> _entries = new(StringComparer.Ordinal);
    private readonly Dictionary<string, byte[]> _contents = [];

    public bool IsRemote => true;

    public bool HasPermissions => true;

    public bool MayHideLinks { get; set; }

    public StringComparer NameComparer => StringComparer.Ordinal;

    public IReadOnlyList<string> Roots => ["/"];

    /// <summary>Paths that fail when they are listed, read or deleted.</summary>
    internal HashSet<string> Broken { get; } = [];

    /// <summary>When set, a read stops half way until this completes.</summary>
    internal TaskCompletionSource? Hold { get; set; }

    /// <summary>When set, listing waits for it.</summary>
    internal Func<string, Task>? BeforeList { get; set; }

    internal int Reading;
    internal int MostReading;

    internal MemoryServer Folder(string path) => Add(path, FileKind.Directory);

    internal MemoryServer Link(string path, string target) => Add(path, FileKind.Link, target: target);

    internal MemoryServer File(string path, string text = "")
    {
        lock (_lock)
        {
            _contents[path] = Encoding.UTF8.GetBytes(text);
        }

        return Add(path, FileKind.File, text.Length);
    }

    internal string Text(string path)
    {
        lock (_lock)
        {
            return Encoding.UTF8.GetString(_contents[path]);
        }
    }

    internal string[] Everything()
    {
        lock (_lock)
        {
            return [.. _entries.Keys];
        }
    }

    public Task<string> GetHomeAsync(CancellationToken cancellationToken) => Task.FromResult("/home");

    public Task<string> CanonicalizeAsync(string path, CancellationToken cancellationToken) => Task.FromResult(RemotePath.Normalize(path));

    public async Task<IReadOnlyList<FileEntry>> ListAsync(string path, CancellationToken cancellationToken)
    {
        await (BeforeList?.Invoke(path) ?? Task.CompletedTask);
        Check(path);
        lock (_lock)
        {
            return path != "/" && !_entries.ContainsKey(path)
                ? throw new FileException(FileError.NotFound, $"{path} does not exist")
                : [.. _entries.Values.Where(entry => entry.Path == RemotePath.Join(path, entry.Name))];
        }
    }

    public Task<FileEntry?> FindAsync(string path, bool followLink, CancellationToken cancellationToken)
    {
        lock (_lock)
        {
            var entry = _entries.GetValueOrDefault(path);
            return Task.FromResult(followLink && entry is { LinkTarget: { } target } ? _entries.GetValueOrDefault(target) : entry);
        }
    }

    public Task CreateDirectoryAsync(string path, CancellationToken cancellationToken)
    {
        lock (_lock)
        {
            if (_entries.ContainsKey(path))
            {
                throw new FileException(FileError.AlreadyExists, $"{path} already exists");
            }
        }

        Folder(path);
        return Task.CompletedTask;
    }

    public async Task RenameAsync(FileEntry entry, string newName, CancellationToken cancellationToken)
    {
        await Task.CompletedTask;
        var target = Join(GetParent(entry.Path), newName);
        Check(target);
        lock (_lock)
        {
            foreach (var old in _entries.Keys.Where(path => path == entry.Path || path.StartsWith(entry.Path + "/", StringComparison.Ordinal)).ToList())
            {
                var path = target + old[entry.Path.Length..];
                _entries.Remove(old, out var moved);
                _entries[path] = moved! with { Path = path, Name = old == entry.Path ? newName : moved.Name };
                if (_contents.Remove(old, out var contents))
                {
                    _contents[path] = contents;
                }
            }
        }
    }

    public Task DeleteAsync(FileEntry entry, CancellationToken cancellationToken)
    {
        Check(entry.Path);
        lock (_lock)
        {
            foreach (var path in _entries.Keys.Where(path => path == entry.Path || path.StartsWith(entry.Path + "/", StringComparison.Ordinal)).ToList())
            {
                _entries.Remove(path);
            }
        }

        return Task.CompletedTask;
    }

    public Task SetPermissionsAsync(string path, PermissionMode mode, CancellationToken cancellationToken)
    {
        lock (_lock)
        {
            _entries[path] = _entries[path] with { Permissions = mode };
        }

        return Task.CompletedTask;
    }

    public async Task ReadAsync(string path, Stream output, CancellationToken cancellationToken)
    {
        Check(path);
        lock (_lock)
        {
            MostReading = Math.Max(MostReading, ++Reading);
        }

        try
        {
            var bytes = Encoding.UTF8.GetBytes(Text(path));
            await output.WriteAsync(bytes.AsMemory(0, bytes.Length / 2), cancellationToken);
            await output.FlushAsync(cancellationToken);
            await (Hold?.Task.WaitAsync(cancellationToken) ?? Task.CompletedTask);
            await output.WriteAsync(bytes.AsMemory(bytes.Length / 2), cancellationToken);
        }
        finally
        {
            Interlocked.Decrement(ref Reading);
        }
    }

    public async Task WriteAsync(string path, Stream input, PermissionMode? permissions, CancellationToken cancellationToken)
    {
        using var reader = new StreamReader(input);
        File(path, await reader.ReadToEndAsync(cancellationToken));
    }

    public Task CopyAttributesAsync(string path, FileEntry source, CancellationToken cancellationToken) => Task.CompletedTask;

    public bool IsSameAs(IFileSystem other) => ReferenceEquals(this, other);

    public string Join(string directory, string name) => RemotePath.GetNameProblem(name) is { } problem
        ? throw new FileException(FileError.InvalidName, problem)
        : RemotePath.Join(directory, name);

    public string GetParent(string path) => RemotePath.GetParent(path);

    public string GetName(string path) => RemotePath.GetName(path);

    public IReadOnlyList<Breadcrumb> GetBreadcrumbs(string path) => RemotePath.GetBreadcrumbs(path);

    public string? GetNameProblem(string name) => RemotePath.GetNameProblem(name);

    public string MakeSafeName(string name) => name;

    private MemoryServer Add(string path, FileKind kind, long size = 0, string? target = null)
    {
        lock (_lock)
        {
            // The name as a hostile server would send it: everything after the parent that exists.
            var parent = _entries.Keys.Where(key => path.StartsWith(key + "/", StringComparison.Ordinal)).MaxBy(key => key.Length) ?? "";
            _entries[path] = new FileEntry
            {
                Name = path[(parent.Length + 1)..],
                Path = path,
                Kind = kind,
                Size = size,
                LinkTarget = target,
                TargetIsDirectory = target is not null && _entries.GetValueOrDefault(target)?.Kind == FileKind.Directory,
                Permissions = new PermissionMode(kind == FileKind.Directory ? 0b111_101_101 : 0b110_100_100),
                IsHidden = path[(parent.Length + 1)..].StartsWith('.'),
            };
            return this;
        }
    }

    private void Check(string path)
    {
        if (Broken.Contains(path))
        {
            throw new FileException(FileError.AccessDenied, $"{path} is not allowed");
        }
    }
}
