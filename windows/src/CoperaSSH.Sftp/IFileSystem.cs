namespace CoperaSSH.Sftp;

/// <summary>
/// One side of a pane or a transfer: this PC or a server. Every failure is a <see cref="FileException"/>, or an
/// <see cref="OperationCanceledException"/>. Members are safe to use from any thread.
/// </summary>
public interface IFileSystem
{
    bool IsRemote { get; }

    /// <summary>False on Windows' own file systems: no Edit Permissions there.</summary>
    bool HasPermissions { get; }

    /// <summary>How names compare here: without case on this PC, with case on a server.</summary>
    StringComparer NameComparer { get; }

    /// <summary>Where browsing can start besides home: the drives of this PC, or <c>/</c>.</summary>
    IReadOnlyList<string> Roots { get; }

    Task<string> GetHomeAsync(CancellationToken cancellationToken);

    /// <summary>The absolute form of what the user typed. Understands <c>~</c>.</summary>
    Task<string> CanonicalizeAsync(string path, CancellationToken cancellationToken);

    /// <summary>What a directory holds, unsorted.</summary>
    Task<IReadOnlyList<FileEntry>> ListAsync(string path, CancellationToken cancellationToken);

    /// <summary><c>null</c> when nothing is there. A link is described itself unless <paramref name="followLink"/>.</summary>
    Task<FileEntry?> FindAsync(string path, bool followLink, CancellationToken cancellationToken);

    Task CreateDirectoryAsync(string path, CancellationToken cancellationToken);

    /// <summary>Fails when the new name is taken. A link is renamed itself.</summary>
    Task RenameAsync(FileEntry entry, string newName, CancellationToken cancellationToken);

    /// <summary>Deletes for good: a file, a link (never what it leads to), or a directory with everything in it.</summary>
    Task DeleteAsync(FileEntry entry, CancellationToken cancellationToken);

    Task SetPermissionsAsync(string path, PermissionMode mode, CancellationToken cancellationToken);

    /// <summary>Copies a file's contents to <paramref name="output"/>.</summary>
    Task ReadAsync(string path, Stream output, CancellationToken cancellationToken);

    /// <summary>
    /// Creates or replaces a file. On failure no half-written file stays, as far as the connection still allows, and the
    /// old file is as it was, except on a server or in a folder that only allows writing over it.
    /// </summary>
    /// <param name="path">The file.</param>
    /// <param name="input">Its contents. Read once, from start to end.</param>
    /// <param name="permissions">Of the source. A file only its owner may read is created that way.</param>
    /// <param name="cancellationToken">Stops the copy.</param>
    Task WriteAsync(string path, Stream input, PermissionMode? permissions, CancellationToken cancellationToken);

    /// <summary>
    /// Whether <see cref="WriteAsync"/> onto this file leaves it as it was until the copy is complete. For a folder: whether that
    /// is so in general for the files in it.
    /// </summary>
    Task<bool> KeepsOldFileAsync(FileEntry existing, CancellationToken cancellationToken) => Task.FromResult(true);

    /// <summary>Whether folders here can be links that cannot be told from folders. A copy into them would follow them.</summary>
    bool MayHideLinks => false;

    /// <summary>
    /// As the other one, for contents that come from another file. Fails, with nothing written, when that is this very file and
    /// writing here would destroy what is being read.
    /// </summary>
    Task WriteAsync(string path, Stream input, PermissionMode? permissions, FileOrigin? origin, CancellationToken cancellationToken) =>
        WriteAsync(path, input, permissions, cancellationToken);

    /// <summary>Gives a copy the permissions (where both sides have them) and the times of its source.</summary>
    Task CopyAttributesAsync(string path, FileEntry source, CancellationToken cancellationToken);

    /// <summary>Both see the same files: the same server session, or this PC twice.</summary>
    bool IsSameAs(IFileSystem other);

    /// <exception cref="FileException">The name would lead out of the directory.</exception>
    string Join(string directory, string name);

    /// <summary>The directory above; a root is its own parent.</summary>
    string GetParent(string path);

    string GetName(string path);

    IReadOnlyList<Breadcrumb> GetBreadcrumbs(string path);

    /// <summary>Why a name typed by the user cannot be used here; <c>null</c> when it can.</summary>
    string? GetNameProblem(string name);

    /// <summary>The nearest name that is allowed here, for one that comes from the other side.</summary>
    string MakeSafeName(string name);
}

/// <summary>Where the contents of a copy come from.</summary>
public sealed record FileOrigin(IFileSystem Side, string Path);
