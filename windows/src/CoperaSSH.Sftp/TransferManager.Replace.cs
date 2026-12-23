namespace CoperaSSH.Sftp;

/// <summary>What must not be lost when something is overwritten.</summary>
public sealed partial class TransferManager
{
    private static readonly TimeSpan CleanUpLimit = TimeSpan.FromSeconds(10);

    /// <summary>
    /// Copies to the destination. When something of another kind is there, the copy is made beside it under a hidden name, and
    /// only once it is complete the two change places and the old one is deleted. Until then the old one is untouched.
    /// </summary>
    private static async Task ReplaceAsync(
        IFileSystem side, string destination, FileEntry? old, Func<string, Task> copyTo, CancellationToken cancellationToken)
    {
        if (old is null)
        {
            await copyTo(destination).ConfigureAwait(false);
            return;
        }

        var (directory, name) = (side.GetParent(destination), side.GetName(destination));
        var partial = side.Join(directory, $".{Guid.NewGuid():N}.part");
        var aside = old with { Name = $".{Guid.NewGuid():N}.old" };
        aside = aside with { Path = side.Join(directory, aside.Name) };
        try
        {
            await copyTo(partial).ConfigureAwait(false);
            cancellationToken.ThrowIfCancellationRequested();
            await SwapAsync(side, partial, name, old, aside).ConfigureAwait(false);
        }
        catch
        {
            await RemoveQuietlyAsync(side, partial).ConfigureAwait(false);
            throw;
        }

        try
        {
            await side.DeleteAsync(aside, CancellationToken.None).ConfigureAwait(false);
        }
        catch (FileException exception)
        {
            throw new FileException(
                exception.Error, $"The copy is complete, but the old “{name}” could not be deleted. It is now called {aside.Name}", exception);
        }
    }

    /// <summary>Not cancelled half way: that would leave neither of the two under the name.</summary>
    private static async Task SwapAsync(IFileSystem side, string partial, string name, FileEntry old, FileEntry aside)
    {
        var copy = await side.FindAsync(partial, followLink: false, CancellationToken.None).ConfigureAwait(false)
            ?? throw new FileException(FileError.NotFound, $"The copy of {name} disappeared");
        await side.RenameAsync(old, aside.Name, CancellationToken.None).ConfigureAwait(false);
        try
        {
            await side.RenameAsync(copy, name, CancellationToken.None).ConfigureAwait(false);
        }
        catch (FileException exception)
        {
            try
            {
                await side.RenameAsync(aside, old.Name, CancellationToken.None).ConfigureAwait(false);
            }
            catch (FileException)
            {
                throw new FileException(exception.Error, $"“{name}” could not be replaced. The old one is now called {aside.Name}", exception);
            }

            throw;
        }
    }

    private static async Task RemoveQuietlyAsync(IFileSystem side, string path)
    {
        using var limit = new CancellationTokenSource(CleanUpLimit);
        try
        {
            if (await side.FindAsync(path, followLink: false, limit.Token).ConfigureAwait(false) is { } left)
            {
                await side.DeleteAsync(left, limit.Token).ConfigureAwait(false);
            }
        }
        catch (Exception exception) when (exception is FileException or OperationCanceledException)
        {
            // The first failure is the one to report.
        }
    }
}
