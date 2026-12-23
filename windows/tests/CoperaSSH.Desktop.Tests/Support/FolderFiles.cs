using CoperaSSH.Sftp;

namespace CoperaSSH.Desktop.Tests;

/// <summary>A temporary folder that plays this PC, or a server.</summary>
internal sealed class FolderFiles(string home, bool isRemote) : IFileSystem
{
    private readonly LocalFileSystem _files = new();

    /// <summary>Copies wait for it.</summary>
    internal TaskCompletionSource? Gate { get; set; }

    internal bool IsGone { get; set; }

    /// <summary>Names of files that are written over directly.</summary>
    internal HashSet<string> Unsafe { get; } = [];

    public bool MayHideLinks { get; set; }

    public bool IsRemote => isRemote;

    public bool HasPermissions => isRemote;

    public StringComparer NameComparer => _files.NameComparer;

    public IReadOnlyList<string> Roots => [home];

    public Task<string> GetHomeAsync(CancellationToken cancellationToken) => Task.FromResult(home);

    public Task<string> CanonicalizeAsync(string path, CancellationToken cancellationToken) => _files.CanonicalizeAsync(path, cancellationToken);

    public Task<IReadOnlyList<FileEntry>> ListAsync(string path, CancellationToken cancellationToken) => IsGone
        ? throw new FileException(FileError.ConnectionLost, "The connection is gone")
        : _files.ListAsync(path, cancellationToken);

    public Task<FileEntry?> FindAsync(string path, bool followLink, CancellationToken cancellationToken) =>
        _files.FindAsync(path, followLink, cancellationToken);

    public Task<bool> KeepsOldFileAsync(FileEntry existing, CancellationToken cancellationToken) => Task.FromResult(!Unsafe.Contains(existing.Name));

    public Task CreateDirectoryAsync(string path, CancellationToken cancellationToken) => _files.CreateDirectoryAsync(path, cancellationToken);

    public Task RenameAsync(FileEntry entry, string newName, CancellationToken cancellationToken) =>
        _files.RenameAsync(entry, newName, cancellationToken);

    public Task DeleteAsync(FileEntry entry, CancellationToken cancellationToken) => _files.DeleteAsync(entry, cancellationToken);

    public Task SetPermissionsAsync(string path, PermissionMode mode, CancellationToken cancellationToken) =>
        _files.SetPermissionsAsync(path, mode, cancellationToken);

    public async Task ReadAsync(string path, Stream output, CancellationToken cancellationToken)
    {
        if (Gate is { } gate)
        {
            await gate.Task.WaitAsync(cancellationToken);
        }

        await _files.ReadAsync(path, output, cancellationToken);
    }

    public Task WriteAsync(string path, Stream input, PermissionMode? permissions, CancellationToken cancellationToken) =>
        _files.WriteAsync(path, input, permissions, cancellationToken);

    public Task CopyAttributesAsync(string path, FileEntry source, CancellationToken cancellationToken) =>
        _files.CopyAttributesAsync(path, source, cancellationToken);

    public bool IsSameAs(IFileSystem other) => ReferenceEquals(this, other);

    public string Join(string directory, string name) => _files.Join(directory, name);

    public string GetParent(string path) => _files.GetParent(path);

    public string GetName(string path) => _files.GetName(path);

    public IReadOnlyList<Breadcrumb> GetBreadcrumbs(string path) => _files.GetBreadcrumbs(path);

    public string? GetNameProblem(string name) => _files.GetNameProblem(name);

    public string MakeSafeName(string name) => _files.MakeSafeName(name);
}
