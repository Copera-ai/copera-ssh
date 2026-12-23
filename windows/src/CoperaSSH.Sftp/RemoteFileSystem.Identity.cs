using CoperaSSH.Ssh;
using Renci.SshNet.Common;
using Renci.SshNet.Sftp;

namespace CoperaSSH.Sftp;

/// <summary>
/// Whether two paths are one file. Writing a file over itself empties it while it is read, and one server can be open in both
/// panes, under two names, show a file through links and other mounts, or run on this PC.
/// </summary>
public sealed partial class RemoteFileSystem
{
    private const int LooksPerTest = 3;

    /// <summary>Enough for file systems that keep every second second, and little if the connection ends before it is undone.</summary>
    private static readonly TimeSpan Shift = TimeSpan.FromSeconds(2);

    /// <summary>One test at a time in the whole app: two on one file would take each other's times for real ones.</summary>
    private static readonly SemaphoreSlim Testing = new(1);

    /// <summary>
    /// Files that are one have the same size and time. Two that merely look alike are told apart by changing the time of the one
    /// at <paramref name="path"/> for a moment and looking at the other. Host names, host keys and paths would not do: cloned
    /// servers share them, and a Windows server does not say where a link leads. In doubt the answer is <c>true</c>: something
    /// else is changing the file, or it has the same size and time and the server does not let us change the time.
    /// </summary>
    internal Task<bool> IsSameFileAsync(string path, IFileSystem source, string sourcePath, CancellationToken cancellationToken) =>
        GuardAsync(path, cancellationToken, async token =>
        {
            if (await LookAsync(path, token).ConfigureAwait(false) is null)
            {
                return false;
            }

            await Testing.WaitAsync(token).ConfigureAwait(false);
            try
            {
                if (source is RemoteFileSystem other && await other.IsUnresolvedLinkAsync(sourcePath, token).ConfigureAwait(false))
                {
                    // On a Windows server. Opening it follows it, which tells the size and nothing else.
                    var leadsTo = await other.FindAsync(sourcePath, followLink: true, token).ConfigureAwait(false);
                    return IsSameServer(other) && leadsTo?.Size == (await LookAsync(path, token).ConfigureAwait(false))?.Size;
                }

                return await TestAsync(path, source, sourcePath, token).ConfigureAwait(false);
            }
            finally
            {
                Testing.Release();
            }
        });

    private async Task<bool> TestAsync(string path, IFileSystem source, string sourcePath, CancellationToken cancellationToken)
    {
        if (await CompareAsync(path, source, sourcePath, cancellationToken).ConfigureAwait(false) is not { } found)
        {
            return false;
        }

        if (found.IsLike != true)
        {
            return found.IsLike is null;
        }

        var (original, mark) = (found.Here.Time, found.Here.Time - Shift);
        try
        {
            await SetTimeAsync(path, mark, cancellationToken).ConfigureAwait(false);
        }
        catch (FileException exception) when (exception.Error != FileError.ConnectionLost)
        {
            return true;
        }

        try
        {
            return await CompareAsync(path, source, sourcePath, cancellationToken).ConfigureAwait(false) is not var (marked, follows)
                || marked.Time != mark || follows != false;
        }
        finally
        {
            await SetTimeAsync(path, original, CancellationToken.None).ConfigureAwait(false);
        }
    }

    /// <summary>
    /// Looks at the file here before and after the other one, so that a change in between is not taken for a difference.
    /// <c>IsLike</c> is <c>null</c> when it kept changing; no result at all when there is no file here any more.
    /// </summary>
    private async Task<((long Size, DateTime Time) Here, bool? IsLike)?> CompareAsync(
        string path, IFileSystem source, string sourcePath, CancellationToken cancellationToken)
    {
        (long Size, DateTime Time) last = default;
        for (var look = 0; look < LooksPerTest; look++)
        {
            var before = await LookAsync(path, cancellationToken).ConfigureAwait(false);
            var there = await source.FindAsync(sourcePath, followLink: true, cancellationToken).ConfigureAwait(false);
            var after = await LookAsync(path, cancellationToken).ConfigureAwait(false);
            if (before is null || after is not { } here)
            {
                return null;
            }

            if (before == after)
            {
                // SFTP counts whole seconds.
                return (here, there is not null && there.Size == here.Size
                    && there.Modified?.ToUnixTimeSeconds() == new DateTimeOffset(here.Time, TimeSpan.Zero).ToUnixTimeSeconds());
            }

            last = here;
        }

        return (last, null);
    }

    private Task<bool> SetTimeAsync(string path, DateTime time, CancellationToken cancellationToken) =>
        ChangeAttributesAsync(path, attributes => attributes.LastWriteTimeUtc = time, cancellationToken);

    private async Task<(long Size, DateTime Time)?> LookAsync(string path, CancellationToken cancellationToken)
    {
        try
        {
            return await _client.GetAttributesAsync(path, cancellationToken).ConfigureAwait(false) is { IsRegularFile: true } file
                ? (file.Size, file.LastWriteTimeUtc)
                : null;
        }
        catch (SftpPathNotFoundException)
        {
            return null;
        }
    }

    private Task<bool> IsUnresolvedLinkAsync(string path, CancellationToken cancellationToken) =>
        GuardAsync(path, cancellationToken, async token =>
            (await _client.GetAttributesAsync(path, token).ConfigureAwait(false)).IsSymbolicLink);

    /// <summary>As far as it can be known.</summary>
    private bool IsSameServer(RemoteFileSystem other)
    {
        var (here, there) = ((SftpConnection)Connection, (SftpConnection)other.Connection);
        return here.HostKey == there.HostKey || here.Address == there.Address;
    }
}
