using System.Net.Sockets;
using Renci.SshNet.Common;

namespace CoperaSSH.Sftp;

/// <summary>Turns the exceptions of SSH.NET and of the local file system into a <see cref="FileException"/>.</summary>
internal static class FileErrors
{
    private const int DiskFull = unchecked((int)0x80070070);
    private const int HandleDiskFull = unchecked((int)0x80070027);

    /// <summary>Runs one operation on <paramref name="path"/>.</summary>
    internal static async Task<T> GuardAsync<T>(string path, Func<Task<T>> work)
    {
        try
        {
            return await work().ConfigureAwait(false);
        }
        catch (Exception exception) when (exception is not (FileException or OperationCanceledException))
        {
            throw Map(exception, path);
        }
    }

    internal static Task GuardAsync(string path, Func<Task> work) => GuardAsync(path, async () =>
    {
        await work().ConfigureAwait(false);
        return true;
    });

    internal static FileException Map(Exception exception, string path)
    {
        var (error, message) = exception switch
        {
            SftpPathNotFoundException or FileNotFoundException or DirectoryNotFoundException =>
                (FileError.NotFound, $"{path} was not found"),
            SftpPermissionDeniedException or UnauthorizedAccessException => (FileError.AccessDenied, $"Access to {path} was denied"),
            SftpException => (FileError.Other, $"The server could not do this with {path}: {exception.Message}"),
            SshException or ObjectDisposedException or SocketException => (FileError.ConnectionLost, "The connection to the server was lost"),
            PathTooLongException => (FileError.InvalidName, $"The path is too long: {path}"),
            ArgumentException or NotSupportedException => (FileError.InvalidName, $"{path} is not a valid path"),
            IOException { HResult: DiskFull or HandleDiskFull } => (FileError.Other, "There is not enough space on the disk"),
            _ => (FileError.Other, $"{path}: {exception.Message}"),
        };
        return new FileException(error, message, exception);
    }
}
