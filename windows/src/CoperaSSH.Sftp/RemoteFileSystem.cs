using System.Diagnostics.CodeAnalysis;
using CoperaSSH.Core;
using CoperaSSH.Ssh;
using Renci.SshNet;
using Renci.SshNet.Common;
using Renci.SshNet.Sftp;

namespace CoperaSSH.Sftp;

/// <summary>
/// The files of a server, over a connection of its own.
/// <para>
/// SSH.NET resolves the links in every path it is given, the last part included: its DeleteFile on a link deletes the file
/// the link leads to. Entries it lists do act on themselves, so renaming and deleting go through a listing here.
/// </para>
/// </summary>
[SuppressMessage("Reliability", "CA1001", Justification = "A token source without a timer or a wait handle holds nothing to release.")]
public sealed partial class RemoteFileSystem : IFileSystem
{
    private const int Lookups = 16;

    /// <summary>The largest block every server accepts. The default of 32 KB halves the speed on slow links.</summary>
    private const uint BlockSize = 64 * 1024;

    private readonly SftpClient _client;
    private readonly CancellationTokenSource _ended = new();

    private RemoteFileSystem(SftpConnection connection, SftpClient client)
    {
        (Connection, _client) = (connection, client);
        connection.Finished.ContinueWith(_ => _ended.Cancel(), TaskScheduler.Default);
    }

    /// <summary>Its stage tells when the pane must connect again. Disconnecting it ends this file system.</summary>
    public ISftpConnection Connection { get; }

    public bool IsRemote => true;

    public bool HasPermissions => true;

    public StringComparer NameComparer => StringComparer.Ordinal;

    public IReadOnlyList<string> Roots => [RemotePath.Root];

    /// <summary>The stage follows a little later than the connection.</summary>
    private bool IsOver
    {
        get
        {
            try
            {
                return _ended.IsCancellationRequested || !_client.IsConnected;
            }
            catch (ObjectDisposedException)
            {
                return true;
            }
        }
    }

    /// <param name="connection">From the SSH transport, once its stage is <see cref="SessionStage.Ready"/>.</param>
    /// <exception cref="FileException">The connection is not open.</exception>
    public static RemoteFileSystem Open(ISftpConnection connection)
    {
        ArgumentNullException.ThrowIfNull(connection);
        if (connection is not SftpConnection { Client: { } client } sftp || connection.Stage is not SessionStage.Ready)
        {
            throw new FileException(FileError.ConnectionLost, "The SFTP connection is not open");
        }

        client.BufferSize = BlockSize;
        return new RemoteFileSystem(sftp, client);
    }

    public Task<string> GetHomeAsync(CancellationToken cancellationToken) =>
        GuardAsync("~", cancellationToken, token => Task.FromResult(_client.WorkingDirectory));

    public Task<string> CanonicalizeAsync(string path, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(path);
        var typed = path.Trim();
        return GuardAsync(typed, cancellationToken, async token =>
        {
            var full = typed is "" or "~" ? _client.WorkingDirectory
                : typed.StartsWith("~/", StringComparison.Ordinal) ? RemotePath.Join(_client.WorkingDirectory, typed[2..])
                : typed;
            return (await _client.GetAsync(full, token).ConfigureAwait(false)).FullName;
        });
    }

    public Task<IReadOnlyList<FileEntry>> ListAsync(string path, CancellationToken cancellationToken) =>
        GuardAsync(path, cancellationToken, async token =>
    {
        var files = await ListFilesAsync(path, token).ConfigureAwait(false);
        var entries = files.Select(file => Describe(file.Attributes, file.Name, RemotePath.Join(path, file.Name))).ToArray();
        var unclear = Enumerable.Range(0, entries.Length)
            .Where(index => entries[index].Kind is FileKind.Link or FileKind.Directory || HasNoType(files[index].Attributes));
        await Parallel.ForEachAsync(
            unclear, new ParallelOptions { MaxDegreeOfParallelism = Lookups, CancellationToken = token },
            async (index, each) => entries[index] = entries[index].Kind switch
            {
                FileKind.Link => await ResolveLinkAsync(entries[index], each).ConfigureAwait(false),
                FileKind.Directory => await UnmaskAsync(entries[index], each).ConfigureAwait(false),
                _ => await UnmaskAsync(
                    await LookAgainAsync(files[index], entries[index], each).ConfigureAwait(false), each).ConfigureAwait(false),
            })
            .ConfigureAwait(false);
        return (IReadOnlyList<FileEntry>)entries;
    });

    public Task<FileEntry?> FindAsync(string path, bool followLink, CancellationToken cancellationToken) =>
        GuardAsync(path, cancellationToken, async token =>
    {
        ISftpFile found;
        try
        {
            found = await _client.GetAsync(path, token).ConfigureAwait(false);
        }
        catch (SftpPathNotFoundException)
        {
            return followLink ? null : await FindDeadLinkAsync(path, token).ConfigureAwait(false);
        }

        var name = RemotePath.GetName(path);
        if (followLink)
        {
            var entry = Describe(found.Attributes, name, path);
            return entry.Kind == FileKind.Link ? await OpenLinkAsync(entry, token).ConfigureAwait(false) : entry;
        }

        if (found.FullName != RemotePath.Normalize(path))
        {
            var realParent = (await _client.GetAsync(RemotePath.GetParent(path), token).ConfigureAwait(false)).FullName;
            if (found.FullName != RemotePath.Join(realParent, name))
            {
                return await FindResolvedAsync(found, path, realParent, token).ConfigureAwait(false);
            }
        }

        var itself = await UnmaskAsync(Describe(found.Attributes, name, path), token).ConfigureAwait(false);
        return itself.Kind == FileKind.Link ? await UseListedNameAsync(itself, token).ConfigureAwait(false) : itself;
    });

    public Task CreateDirectoryAsync(string path, CancellationToken cancellationToken) =>
        GuardAsync(path, cancellationToken, token => _client.CreateDirectoryAsync(path, token));

    public Task RenameAsync(FileEntry entry, string newName, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(entry);
        return GuardAsync(entry.Path, cancellationToken, async token =>
        {
            var target = Join(RemotePath.GetParent(entry.Path), newName);
            if (await FindAsync(target, followLink: false, token).ConfigureAwait(false) is { } existing
                && (existing.Name == newName || existing.Name != entry.Name))
            {
                throw new FileException(FileError.AlreadyExists, $"{newName} already exists");
            }

            var file = await FindListedAsync(entry, token).ConfigureAwait(false);
            await Task.Run(() => file.MoveTo(target), token).ConfigureAwait(false);
        });
    }

    public Task DeleteAsync(FileEntry entry, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(entry);
        return GuardAsync(entry.Path, cancellationToken, async token =>
            await DeleteTreeAsync(await FindListedAsync(entry, token).ConfigureAwait(false), token).ConfigureAwait(false));
    }

    public Task SetPermissionsAsync(string path, PermissionMode mode, CancellationToken cancellationToken) =>
        ChangeAttributesAsync(path, attributes => attributes.SetPermissions(mode.ToDecimalDigits()), cancellationToken);

    /// <summary>Fewer bytes than the size the server gave are a failure. More are not: logs grow, and some system files say 0.</summary>
    public Task ReadAsync(string path, Stream output, CancellationToken cancellationToken) =>
        GuardAsync(path, cancellationToken, async token =>
        {
            var file = await _client.GetAsync(path, token).ConfigureAwait(false);
            await using var counted = new CountingOutput(output);
            await _client.DownloadFileAsync(path, counted, token).ConfigureAwait(false);
            if (!file.IsSymbolicLink && counted.Count < file.Attributes.Size && !SaysTooMuch(file.FullName))
            {
                throw new FileException(
                    FileError.Other, $"The server sent only {counted.Count} of the {file.Attributes.Size} bytes of {file.Name}");
            }
        });

    public Task CopyAttributesAsync(string path, FileEntry source, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(source);
        return source is { Permissions: null, Modified: null } ? Task.CompletedTask : ChangeAttributesAsync(path, attributes =>
        {
            if (source.Permissions is { } mode)
            {
                attributes.SetPermissions(mode.ToDecimalDigits());
            }

            if (source.Modified is { } modified)
            {
                attributes.LastWriteTimeUtc = modified.UtcDateTime;
            }
        }, cancellationToken);
    }

    public bool IsSameAs(IFileSystem other) => other is RemoteFileSystem remote && remote._client == _client;

    public string Join(string directory, string name) => RemotePath.GetNameProblem(name) is { } problem
        ? throw new FileException(FileError.InvalidName, $"{problem} ({name})")
        : RemotePath.Join(directory, name);

    public string GetParent(string path) => RemotePath.GetParent(path);

    public string GetName(string path) => RemotePath.GetName(path);

    public IReadOnlyList<Breadcrumb> GetBreadcrumbs(string path) => RemotePath.GetBreadcrumbs(path);

    public string? GetNameProblem(string name) => RemotePath.GetNameProblem(name);

    public string MakeSafeName(string name) => name;

    private static FileEntry Describe(SftpFileAttributes attributes, string name, string path) => new()
    {
        Name = name,
        Path = path,
        Kind = attributes switch
        {
            { IsDirectory: true } => FileKind.Directory,
            { IsRegularFile: true } => FileKind.File,
            { IsSymbolicLink: true } => FileKind.Link,
            _ => FileKind.Other,
        },
        Size = Math.Max(0, attributes.Size),
        Modified = attributes.LastWriteTimeUtc.Year < 1970 ? null : new DateTimeOffset(attributes.LastWriteTimeUtc, TimeSpan.Zero),
        Permissions = ReadPermissions(attributes),
        UserId = attributes.UserId < 0 ? null : attributes.UserId,
        GroupId = attributes.GroupId < 0 ? null : attributes.GroupId,
        IsHidden = name.StartsWith('.'),
    };

    /// <summary>SSH.NET shows the bits one by one only.</summary>
    private static PermissionMode ReadPermissions(SftpFileAttributes attributes) => new(new[]
    {
        attributes.IsUIDBitSet, attributes.IsGroupIDBitSet, attributes.IsStickyBitSet,
        attributes.OwnerCanRead, attributes.OwnerCanWrite, attributes.OwnerCanExecute,
        attributes.GroupCanRead, attributes.GroupCanWrite, attributes.GroupCanExecute,
        attributes.OthersCanRead, attributes.OthersCanWrite, attributes.OthersCanExecute,
    }.Aggregate(0, (bits, on) => (bits << 1) | (on ? 1 : 0)));

    /// <summary>
    /// The entries of a directory. The server chooses the names: one that is not a plain name could point anywhere, so it
    /// is left out. One listed twice counts once.
    /// </summary>
    private async Task<IReadOnlyList<ISftpFile>> ListFilesAsync(string path, CancellationToken cancellationToken)
    {
        List<ISftpFile> files = [];
        await foreach (var file in _client.ListDirectoryAsync(path, cancellationToken).ConfigureAwait(false))
        {
            files.Add(file);
        }

        // Every entry's full name starts with the same directory, unless the server slipped a slash into a name.
        var directory = files.Count == 0 ? "" : (await _client.GetAsync(path, cancellationToken).ConfigureAwait(false)).FullName;
        return
        [
            .. files.Where(file => RemotePath.GetNameProblem(file.Name) is null && file.FullName == RemotePath.Join(directory, file.Name))
                .DistinctBy(file => file.Name),
        ];
    }

    /// <summary>In Linux's <c>/sys</c> every file says 4096 bytes and holds a few.</summary>
    internal static bool SaysTooMuch(string path) => path.StartsWith("/sys/", StringComparison.Ordinal);

    private static bool HasNoType(SftpFileAttributes attributes) => attributes is
    {
        IsDirectory: false, IsRegularFile: false, IsSymbolicLink: false, IsSocket: false, IsNamedPipe: false,
        IsBlockDevice: false, IsCharacterDevice: false,
    };

    /// <summary>A server may leave the type out of a listing. Asked about one file, most tell it.</summary>
    private async Task<FileEntry> LookAgainAsync(ISftpFile listed, FileEntry entry, CancellationToken cancellationToken)
    {
        try
        {
            var file = await _client.GetAsync(listed.FullName, cancellationToken).ConfigureAwait(false);
            return file.FullName == listed.FullName
                ? Describe(file.Attributes, entry.Name, entry.Path)
                : entry with { Kind = FileKind.Link, LinkTarget = file.FullName, TargetIsDirectory = file.IsDirectory };
        }
        catch (SftpException)
        {
            return entry; // gone, or not for this user
        }
    }

    private async Task<FileEntry> ResolveLinkAsync(FileEntry entry, CancellationToken cancellationToken)
    {
        if (entry.Kind != FileKind.Link)
        {
            return entry;
        }

        try
        {
            var target = await _client.GetAsync(entry.Path, cancellationToken).ConfigureAwait(false);
            return target.FullName == entry.Path
                ? entry with { TargetIsDirectory = await CanListAsync(entry.Path, cancellationToken).ConfigureAwait(false) }
                : entry with { LinkTarget = target.FullName, TargetIsDirectory = target.IsDirectory };
        }
        catch (SftpException)
        {
            return entry; // leads nowhere, or somewhere the user may not look
        }
    }

    /// <summary>
    /// Windows' OpenSSH does not say where a link leads, and SSH.NET only ever asks about the link itself. Listing and
    /// opening it do follow it.
    /// </summary>
    private async Task<FileEntry> OpenLinkAsync(FileEntry link, CancellationToken cancellationToken)
    {
        if (await CanListAsync(link.Path, cancellationToken).ConfigureAwait(false))
        {
            return link with { Kind = FileKind.Directory };
        }

        try
        {
            await using var file = await _client.OpenAsync(link.Path, FileMode.Open, FileAccess.Read, cancellationToken).ConfigureAwait(false);
            return link with { Kind = FileKind.File, Size = await Task.Run(() => file.Length, cancellationToken).ConfigureAwait(false) };
        }
        catch (SftpException)
        {
            return link; // leads nowhere, or not to a file
        }
    }

    private async Task<bool> CanListAsync(string path, CancellationToken cancellationToken)
    {
        try
        {
            await foreach (var _ in _client.ListDirectoryAsync(path, cancellationToken).ConfigureAwait(false))
            {
                break;
            }

            return true;
        }
        catch (SftpException)
        {
            return false;
        }
    }

    private async Task<ISftpFile> FindListedAsync(FileEntry entry, CancellationToken cancellationToken) =>
        (await ListFilesAsync(RemotePath.GetParent(entry.Path), cancellationToken).ConfigureAwait(false))
            .FirstOrDefault(file => file.Name == entry.Name)
        ?? throw new FileException(FileError.NotFound, $"{entry.Path} was not found");

    private Task<bool> ChangeAttributesAsync(string path, Action<SftpFileAttributes> change, CancellationToken cancellationToken) =>
        GuardAsync(path, cancellationToken, async token =>
        {
            var attributes = await _client.GetAttributesAsync(path, token).ConfigureAwait(false);
            change(attributes);
            await Task.Run(() => _client.SetAttributes(path, attributes), token).ConfigureAwait(false);
        });

    /// <summary>
    /// SSH.NET never completes the requests that are open when the connection ends, but it does honour cancellation: so
    /// the end of the connection cancels them.
    /// </summary>
#pragma warning disable CA1068 // The work reads better as the last argument: it is most of the method.
    private async Task<T> GuardAsync<T>(string path, CancellationToken cancellationToken, Func<CancellationToken, Task<T>> work)
    {
        using var stop = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken, _ended.Token);
        try
        {
            return await FileErrors.GuardAsync(path, () => work(stop.Token)).ConfigureAwait(false);
        }
        catch (Exception exception) when (!cancellationToken.IsCancellationRequested && IsOver)
        {
            // Requests that were under way fail in many ways then; this is the reason of them all.
            throw new FileException(FileError.ConnectionLost, "The connection to the server was lost", exception);
        }
    }

    private Task<bool> GuardAsync(string path, CancellationToken cancellationToken, Func<CancellationToken, Task> work) =>
        GuardAsync(path, cancellationToken, async token =>
        {
            await work(token).ConfigureAwait(false);
            return true;
        });
#pragma warning restore CA1068
}
