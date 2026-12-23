using Renci.SshNet.Common;
using Renci.SshNet.Sftp;

namespace CoperaSSH.Sftp;

/// <summary>Links the server does not show as such. Taken for folders or files, they would lead a copy or a deletion elsewhere.</summary>
public sealed partial class RemoteFileSystem
{
    /// <summary>From later versions of SFTP. The version in use has only the plain failure for it.</summary>
    private const StatusCode DirectoryNotEmpty = (StatusCode)18;

    /// <summary>What this server says of a folder that is certainly no link. Asked once.</summary>
    private StatusCode? _answerForFolder;

    /// <summary>
    /// Windows' OpenSSH lists a junction as a folder and resolves nothing. Asked where a junction leads, it calls that a bad message,
    /// while a folder is a plain failure. Newer ones may answer. A server that calls every folder a bad message tells nothing.
    /// </summary>
    private async Task<bool> IsJunctionAsync(string path, CancellationToken cancellationToken)
    {
        if (!IsWindowsServer(_client.ConnectionInfo.ServerVersion, path))
        {
            return false;
        }

        // The top of a drive is no junction.
        _answerForFolder ??= await AskAsync(path is ['/', _, ':', ..] ? path[..3] + "/" : "/").ConfigureAwait(false);
        var answer = await AskAsync(path).ConfigureAwait(false);
        return answer is StatusCode.Ok or StatusCode.BadMessage && answer != _answerForFolder;

        Task<StatusCode> AskAsync(string asked) => Ssh.SshNetInternals.ReadLinkAsync(_client, asked, cancellationToken);
    }

    /// <summary>Whether junctions here can look like folders. Known once a folder was looked at.</summary>
    public bool MayHideLinks => IsWindowsServer(_client.ConnectionInfo.ServerVersion, _client.WorkingDirectory)
        && !(_answerForFolder == StatusCode.Failure && IsKnownToTellJunctions(_client.ConnectionInfo.ServerVersion));

    /// <summary>9.5 was tested. Another server may well call junctions and folders the same.</summary>
    internal static bool IsKnownToTellJunctions(string? version)
    {
        const string Product = "OpenSSH_for_Windows_";
        var start = version?.IndexOf(Product, StringComparison.OrdinalIgnoreCase) ?? -1;
        return start >= 0
            && Version.TryParse(string.Concat(version![(start + Product.Length)..].TakeWhile(letter => char.IsAsciiDigit(letter) || letter == '.')), out var number)
            && number >= new Version(9, 5);
    }

    /// <summary>A junction becomes the link it is.</summary>
    private async Task<FileEntry> UnmaskAsync(FileEntry entry, CancellationToken cancellationToken) =>
        entry.Kind == FileKind.Directory && await IsJunctionAsync(entry.Path, cancellationToken).ConfigureAwait(false)
            ? entry with { Kind = FileKind.Link, TargetIsDirectory = true }
            : entry;

    /// <summary>
    /// What is at a path that the server resolved to another one: a link, or the same item where upper and lower case (or two
    /// ways to write an accent) do not matter. There a link can also be listed under a name that differs only so.
    /// </summary>
    private async Task<FileEntry> FindResolvedAsync(ISftpFile found, string path, string realParent, CancellationToken cancellationToken)
    {
        var (name, parent) = (RemotePath.GetName(path), RemotePath.GetParent(path));
        if (RemotePath.GetParent(found.FullName) == realParent && IsSameName(RemotePath.GetName(found.FullName), name))
        {
            return Describe(found.Attributes, name, path);
        }

        var files = await ListFilesAsync(parent, cancellationToken).ConfigureAwait(false);
        var listed = files.FirstOrDefault(file => file.Name == name) ?? files.FirstOrDefault(file => IsSameName(file.Name, name));
        return listed is null
            ? Describe(found.Attributes, name, path) with { Kind = FileKind.Link, LinkTarget = found.FullName, TargetIsDirectory = found.IsDirectory }
            : await ResolveLinkAsync(
                Describe(listed.Attributes, listed.Name, RemotePath.Join(parent, listed.Name)), cancellationToken).ConfigureAwait(false);
    }

    /// <summary>A link that leads nowhere looks absent, but a file written to it would appear where it leads.</summary>
    private async Task<FileEntry?> FindDeadLinkAsync(string path, CancellationToken cancellationToken)
    {
        if (await Ssh.SshNetInternals.ReadLinkAsync(_client, path, cancellationToken).ConfigureAwait(false) != StatusCode.Ok)
        {
            return null;
        }

        var link = new FileEntry { Name = RemotePath.GetName(path), Path = path, Kind = FileKind.Link };
        return await UseListedNameAsync(link, cancellationToken).ConfigureAwait(false);
    }

    /// <summary>With the name it is listed under: only that one can be renamed or deleted.</summary>
    private async Task<FileEntry> UseListedNameAsync(FileEntry link, CancellationToken cancellationToken)
    {
        var parent = RemotePath.GetParent(link.Path);
        var files = await ListFilesAsync(parent, cancellationToken).ConfigureAwait(false);
        return files.Any(file => file.Name == link.Name) || files.FirstOrDefault(file => IsSameName(file.Name, link.Name)) is not { } listed
            ? link
            : link with { Name = listed.Name, Path = RemotePath.Join(parent, listed.Name) };
    }

    private static bool IsSameName(string left, string right) =>
        left == right || string.Equals(Normalize(left), Normalize(right), StringComparison.OrdinalIgnoreCase);

    private static string Normalize(string name)
    {
        try
        {
            return name.Normalize();
        }
        catch (ArgumentException)
        {
            return name; // not valid Unicode
        }
    }

    private async Task DeleteTreeAsync(ISftpFile file, CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();
        var isWindows = IsWindowsServer(_client.ConnectionInfo.ServerVersion, file.FullName);
        if (!file.IsDirectory)
        {
            try
            {
                await file.DeleteAsync(cancellationToken).ConfigureAwait(false);
            }
            catch (SftpException) when (isWindows && file.IsSymbolicLink)
            {
                // A link to a folder is removed like a folder there. This server resolves no paths, so it is the link that goes.
                await _client.DeleteDirectoryAsync(file.FullName, cancellationToken).ConfigureAwait(false);
            }

            return;
        }

        // An empty folder and a junction go at once: this takes the junction only. Only a folder with something in it is a reason to go
        // in, never one that may not be deleted: that could be a junction, and what it leads to would be emptied.
        try
        {
            await DeleteItselfAsync(file, cancellationToken).ConfigureAwait(false);
            return;
        }
        catch (FileException exception) when (exception.InnerException is SftpException { StatusCode: StatusCode.Failure or DirectoryNotEmpty })
        {
        }

        if (await IsJunctionAsync(file.FullName, cancellationToken).ConfigureAwait(false))
        {
            throw new FileException(FileError.Other, $"{file.FullName} leads to another folder and could not be deleted");
        }

        foreach (var child in await ListFilesAsync(file.FullName, cancellationToken).ConfigureAwait(false))
        {
            // Someone could have put a link in the directory's place meanwhile.
            if (child.FullName != RemotePath.Join(file.FullName, child.Name))
            {
                throw new FileException(FileError.Other, $"{file.FullName} changed while it was being deleted");
            }

            await DeleteTreeAsync(child, cancellationToken).ConfigureAwait(false);
        }

        await DeleteItselfAsync(file, cancellationToken).ConfigureAwait(false);
    }

    /// <summary>A failure names this item, not the folder the user chose.</summary>
    private static Task DeleteItselfAsync(ISftpFile file, CancellationToken cancellationToken) =>
        FileErrors.GuardAsync(file.FullName, () => file.DeleteAsync(cancellationToken));
}
