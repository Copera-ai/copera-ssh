namespace CoperaSSH.Sftp;

public sealed partial class BrowserModel
{
    private const string NewFolderName = "New folder";

    /// <summary><c>New folder</c>, then <c>New folder 2</c> and so on.</summary>
    public string SuggestedNewFolderName
    {
        get
        {
            var taken = Entries.Select(entry => entry.Name).ToHashSet(FileSystem.NameComparer);
            return Enumerable.Range(1, taken.Count + 1).Select(number => number == 1 ? NewFolderName : $"{NewFolderName} {number}")
                .First(name => !taken.Contains(name));
        }
    }

    /// <summary>Whether a menu item is enabled for the current selection.</summary>
    public bool IsEnabled(BrowserAction action) => action switch
    {
        BrowserAction.Open or BrowserAction.Rename => SelectedEntries.Count == 1,
        BrowserAction.EditPermissions => FileSystem.HasPermissions && SelectedEntries is [{ Permissions: not null }],
        BrowserAction.CopyToTarget or BrowserAction.Delete => SelectedEntries.Count > 0,
        BrowserAction.SelectAll => VisibleEntries.Count > 0,
        BrowserAction.NewFolder => Path.Length > 0,
        _ => true,
    };

    /// <summary>Opens a folder. False for a file, which the view handles, and when the folder cannot be opened.</summary>
    public Task<bool> OpenAsync(FileEntry entry)
    {
        ArgumentNullException.ThrowIfNull(entry);
        return entry.IsNavigable ? NavigateAsync(entry.Path) : Task.FromResult(false);
    }

    /// <summary>"Copy to target directory": queues the selection for the directory open in the other pane.</summary>
    public IReadOnlyList<Guid> CopySelection(BrowserModel target, TransferManager transfers)
    {
        ArgumentNullException.ThrowIfNull(target);
        ArgumentNullException.ThrowIfNull(transfers);
        return target.Path.Length == 0
            ? []
            : [.. SelectedEntries.Select(entry => transfers.Enqueue(
                new TransferRequest(FileSystem, entry.Path, target.FileSystem, target.Path)))];
    }

    public async Task RenameAsync(FileEntry entry, string newName)
    {
        ArgumentNullException.ThrowIfNull(entry);
        ArgumentNullException.ThrowIfNull(newName);
        var name = newName.Trim();
        if (name != entry.Name && IsUsable(name))
        {
            await ChangeAsync(() => FileSystem.RenameAsync(entry, name, CancellationToken.None), select: name);
        }
    }

    /// <summary><c>null</c> when nothing is selected.</summary>
    public DeleteConfirmation? RequestDelete()
    {
        var entries = SelectedEntries;
        return entries.Count == 0 ? null : new DeleteConfirmation(
            entries,
            entries.Count == 1 ? $"Delete “{entries[0].Name}”?" : $"Delete {entries.Count} items?",
            entries.Any(entry => entry.Kind == FileKind.Directory)
                ? "Folders are deleted with everything in them. This cannot be undone."
                : "This cannot be undone.");
    }

    /// <summary>Deletes what was confirmed. One that fails does not stop the others; the first failure is shown.</summary>
    public async Task DeleteAsync(DeleteConfirmation confirmation)
    {
        ArgumentNullException.ThrowIfNull(confirmation);
        FileException? failure = null;
        foreach (var entry in confirmation.Entries)
        {
            try
            {
                await FileSystem.DeleteAsync(entry, CancellationToken.None);
            }
            catch (FileException exception)
            {
                failure ??= exception;
            }
        }

        await RefreshAsync();
        LastError = failure ?? LastError;
    }

    public async Task CreateFolderAsync(string name)
    {
        ArgumentNullException.ThrowIfNull(name);
        var trimmed = name.Trim();
        if (IsUsable(trimmed))
        {
            await ChangeAsync(
                () => FileSystem.CreateDirectoryAsync(FileSystem.Join(Path, trimmed), CancellationToken.None), select: trimmed);
        }
    }

    public Task SetPermissionsAsync(FileEntry entry, PermissionMode mode)
    {
        ArgumentNullException.ThrowIfNull(entry);
        return ChangeAsync(() => FileSystem.SetPermissionsAsync(entry.Path, mode, CancellationToken.None));
    }

    public void SelectAll() => Selection = VisibleEntries.Select(entry => entry.Path).ToHashSet();

    /// <summary>Hiding also deselects what disappears.</summary>
    public void ToggleHiddenFiles()
    {
        ShowHidden = !ShowHidden;
        if (!ShowHidden)
        {
            Selection = SelectedEntries.Where(entry => !entry.IsHidden).Select(entry => entry.Path).ToHashSet();
        }
    }

    private bool IsUsable(string name)
    {
        if (FileSystem.GetNameProblem(name) is not { } problem)
        {
            return true;
        }

        LastError = new FileException(FileError.InvalidName, problem);
        return false;
    }

    private async Task ChangeAsync(Func<Task> change, string? select = null)
    {
        try
        {
            await change();
        }
        catch (FileException exception)
        {
            LastError = exception;
            return;
        }

        await RefreshAsync();
        if (select is not null)
        {
            Selection = Entries.Where(entry => entry.Name == select).Select(entry => entry.Path).ToHashSet();
        }
    }
}
