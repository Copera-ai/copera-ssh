using Renci.SshNet.Common;
using Renci.SshNet.Sftp;

namespace CoperaSSH.Sftp;

/// <summary>
/// Uploads. One that replaces a file goes to a new file beside it, which takes the old one's place once it is complete: until
/// then the old file is untouched. Where that is not possible the upload writes over the old file, and stopping it loses both.
/// </summary>
public sealed partial class RemoteFileSystem
{
    private const int ModeBits = 0b111_111_111;

    /// <summary>For a cancelled upload: to receive the answers under way and close the file.</summary>
    private static readonly TimeSpan CloseLimit = TimeSpan.FromSeconds(5);

    /// <summary>Whether the server can rename a file over another one. Asked once.</summary>
    private bool? _canRenameOver;

    public Task<bool> KeepsOldFileAsync(FileEntry existing, CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(existing);
        return GuardAsync(existing.Path, cancellationToken, async token =>
        {
            if (existing.Kind == FileKind.Directory)
            {
                return await CanRenameOverAsync(existing.Path, token).ConfigureAwait(false);
            }

            if (await CreateReplacementAsync(existing.Path, secret: null, token).ConfigureAwait(false) is not var (partial, _))
            {
                return false;
            }

            await DeleteQuietlyAsync(partial).ConfigureAwait(false);
            return true;
        });
    }

    public Task WriteAsync(string path, Stream input, PermissionMode? permissions, CancellationToken cancellationToken) =>
        WriteAsync(path, input, permissions, origin: null, cancellationToken);

    /// <summary>Replacing a file is safe even when it is the very file being read. Writing over it is not, so then they are compared.</summary>
    public Task WriteAsync(string path, Stream input, PermissionMode? permissions, FileOrigin? origin, CancellationToken cancellationToken) =>
        GuardAsync(path, cancellationToken, async token =>
        {
            PermissionMode? secret = permissions is { } mode && !mode.Has(PermissionScope.Group, PermissionBits.Read)
                && !mode.Has(PermissionScope.Others, PermissionBits.Read)
                    ? mode.With(PermissionScope.Owner, PermissionBits.Write, on: true)
                    : null;
            if (await CreateReplacementAsync(path, secret, token).ConfigureAwait(false) is var (partial, target))
            {
                try
                {
                    await UploadAsync(partial, input, token).ConfigureAwait(false);

                    // Not cancelled any more: nobody would know which of the two files is there.
                    await Task.Run(() => _client.RenameFile(partial, target, isPosix: true), CancellationToken.None)
                        .WaitAsync(_ended.Token).ConfigureAwait(false);
                }
                catch
                {
                    await DeleteQuietlyAsync(partial).ConfigureAwait(false);
                    throw;
                }

                return;
            }

            using var alone = await PathLock.TakeAsync(
                ((Ssh.SftpConnection)Connection).HostKey, await RealPathAsync(path, token).ConfigureAwait(false), token).ConfigureAwait(false);
            if (origin is not null && await IsSameFileAsync(path, origin.Side, origin.Path, token).ConfigureAwait(false))
            {
                throw new FileException(
                    FileError.Other, $"“{RemotePath.GetName(path)}” is the same file on both sides, so it was not overwritten");
            }

            if (secret is { } restricted)
            {
                await CreatePrivateAsync(path, restricted, token).ConfigureAwait(false);
            }

            await UploadAsync(path, input, token).ConfigureAwait(false);
        });

    /// <summary>Where a path leads, as far as the server says. Works for a file that is still to be made.</summary>
    private async Task<string> RealPathAsync(string path, CancellationToken cancellationToken)
    {
        try
        {
            return (await _client.GetAsync(path, cancellationToken).ConfigureAwait(false)).FullName;
        }
        catch (SftpException)
        {
        }

        try
        {
            var parent = await _client.GetAsync(RemotePath.GetParent(path), cancellationToken).ConfigureAwait(false);
            return RemotePath.Join(parent.FullName, RemotePath.GetName(path));
        }
        catch (SftpException)
        {
            return path;
        }
    }

    /// <summary>Writes the file itself, and deletes it when it cannot be completed.</summary>
    private async Task UploadAsync(string path, Stream input, CancellationToken cancellationToken)
    {
        await using var contents = new UploadSource(input, cancellationToken);
        using var abort = CancellationTokenSource.CreateLinkedTokenSource(_ended.Token);
        await using var limit = cancellationToken.Register(() => abort.CancelAfter(CloseLimit));
        try
        {
            await _client.UploadFileAsync(contents, path, abort.Token).ConfigureAwait(false);
            contents.Failure?.Throw();
            var stored = await _client.GetAttributesAsync(path, abort.Token).ConfigureAwait(false);
            if (stored is { IsRegularFile: true, Size: >= 0 } && stored.Size != contents.Count)
            {
                throw new FileException(
                    FileError.Other, $"The server stored {stored.Size} of the {contents.Count} bytes of {RemotePath.GetName(path)}");
            }
        }
        catch when (contents.WasRead)
        {
            // Once reading began the server had opened, and emptied, the file.
            await DeleteQuietlyAsync(path).ConfigureAwait(false);
            cancellationToken.ThrowIfCancellationRequested();
            throw;
        }
    }

    /// <summary>
    /// An empty file beside the one to replace, with its owner, group and permissions, and the path to rename it to. That is
    /// where the server says <paramref name="path"/> leads, so a link stays a link.
    /// <c>null</c> to write to the path itself: it is new or no plain file, or a replacement would not be the same as writing to
    /// the old one, because the folder, the owner or the server does not allow it. All this is known before anything is sent.
    /// </summary>
    private async Task<(string Partial, string Target)?> CreateReplacementAsync(
        string path, PermissionMode? secret, CancellationToken cancellationToken)
    {
        string? created = null;
        try
        {
            var old = await _client.GetAsync(path, cancellationToken).ConfigureAwait(false);
            if (!old.IsRegularFile || !await CanRenameOverAsync(RemotePath.GetParent(old.FullName), cancellationToken).ConfigureAwait(false))
            {
                return null;
            }

            // A file the user may not write stays protected, although its folder would allow replacing it.
            await OpenAndCloseAsync(old.FullName, FileMode.Open, cancellationToken).ConfigureAwait(false);

            var partial = NewPartialPath(RemotePath.GetParent(old.FullName));
            created = partial;
            await OpenAndCloseAsync(partial, FileMode.CreateNew, cancellationToken).ConfigureAwait(false);
            if (await CopyIdentityAsync(old.Attributes, partial, secret, cancellationToken).ConfigureAwait(false))
            {
                return (partial, old.FullName);
            }
        }
        catch (SftpException)
        {
            // Not possible here. Writing to the path itself works, or fails with the reason to show.
        }
        catch when (created is not null)
        {
            await DeleteQuietlyAsync(created).ConfigureAwait(false);
            throw;
        }

        if (created is not null)
        {
            await DeleteQuietlyAsync(created).ConfigureAwait(false);
        }

        return null;
    }

    /// <summary>
    /// Whether the new file has, or could be given, the owner, group and mode of the old one, as the server confirms afterwards.
    /// Its set-user-id bits are not copied: writing to a file removes them too.
    /// </summary>
    private async Task<bool> CopyIdentityAsync(
        SftpFileAttributes old, string partial, PermissionMode? secret, CancellationToken cancellationToken)
    {
        var mode = secret ?? new PermissionMode(ReadPermissions(old).Bits & ModeBits);
        var now = await _client.GetAttributesAsync(partial, cancellationToken).ConfigureAwait(false);
        if (!HasOwnerOf(now))
        {
            (now.UserId, now.GroupId) = (old.UserId, old.GroupId);
            await Task.Run(() => _client.SetAttributes(partial, now), cancellationToken).ConfigureAwait(false);
        }

        if (!HasMode(now))
        {
            await SetPermissionsAsync(partial, mode, cancellationToken).ConfigureAwait(false);
        }

        // Some servers accept a change and ignore it.
        now = await _client.GetAttributesAsync(partial, cancellationToken).ConfigureAwait(false);
        return HasOwnerOf(now) && HasMode(now);

        bool HasOwnerOf(SftpFileAttributes file) => old is { UserId: >= 0, GroupId: >= 0 } && (file.UserId, file.GroupId) == (old.UserId, old.GroupId);
        bool HasMode(SftpFileAttributes file) => (ReadPermissions(file).Bits & ModeBits) == mode.Bits;
    }

    /// <summary>
    /// Plain SFTP refuses to rename over a file; OpenSSH and others have an extension that does it in one step. Never on Windows:
    /// who may read a file is in its access list there, which SFTP does not show, so a private file would be replaced by one
    /// with the rights of its folder.
    /// </summary>
    private async Task<bool> CanRenameOverAsync(string directory, CancellationToken cancellationToken)
    {
        if (_canRenameOver is { } known)
        {
            return known;
        }

        if (IsWindowsServer(_client.ConnectionInfo.ServerVersion, directory))
        {
            _canRenameOver = false;
            return false;
        }

        try
        {
            // SSH.NET does not tell which extensions there are. A file that does not exist tells it without changing anything.
            var (from, to) = (NewPartialPath(directory), NewPartialPath(directory));
            await Task.Run(() => _client.RenameFile(from, to, isPosix: true), cancellationToken).ConfigureAwait(false);
            _canRenameOver = false;
        }
        catch (SftpPathNotFoundException)
        {
            _canRenameOver = true;
        }
        catch (Exception exception) when (exception is NotSupportedException or SftpException)
        {
            _canRenameOver = false;
        }

        return _canRenameOver.Value;
    }

    /// <param name="version">As the server introduced itself.</param>
    /// <param name="path">Of the server. With a drive on Windows: <c>/C:/Users/x</c>.</param>
    internal static bool IsWindowsServer(string? version, string path) =>
        path is ['/', _, ':', ..] || (version ?? "").Contains("Windows", StringComparison.OrdinalIgnoreCase)
        || (version ?? "").Contains("Bitvise", StringComparison.OrdinalIgnoreCase);

    private static string NewPartialPath(string directory) => RemotePath.Join(directory, $".{Guid.NewGuid():N}.part");

    private async Task OpenAndCloseAsync(string path, FileMode mode, CancellationToken cancellationToken) =>
        await (await _client.OpenAsync(path, mode, FileAccess.Write, cancellationToken).ConfigureAwait(false))
            .DisposeAsync().ConfigureAwait(false);

    /// <summary>For a file only its owner may read: nobody else can open it while it is being written.</summary>
    private async Task CreatePrivateAsync(string path, PermissionMode mode, CancellationToken cancellationToken)
    {
        await OpenAndCloseAsync(path, FileMode.OpenOrCreate, cancellationToken).ConfigureAwait(false);
        await SetPermissionsAsync(path, mode, cancellationToken).ConfigureAwait(false);
    }

    private async Task DeleteQuietlyAsync(string path)
    {
        try
        {
            await _client.DeleteFileAsync(path, _ended.Token).WaitAsync(TimeSpan.FromSeconds(10)).ConfigureAwait(false);
        }
        catch (Exception exception) when (exception is SshException or ObjectDisposedException or TimeoutException or OperationCanceledException)
        {
            // The first failure is the one to report.
        }
    }
}
