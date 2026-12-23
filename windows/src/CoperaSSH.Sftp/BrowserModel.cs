using System.Globalization;
using CoperaSSH.Core;

namespace CoperaSSH.Sftp;

/// <summary>The Actions menu of a pane.</summary>
public enum BrowserAction
{
    Open,
    CopyToTarget,
    Rename,
    Delete,
    Refresh,
    NewFolder,
    ToggleHiddenFiles,
    EditPermissions,
    SelectAll,
    Close,
}

/// <summary>A delete the user must confirm.</summary>
public sealed record DeleteConfirmation(IReadOnlyList<FileEntry> Entries, string Title, string Message);

/// <summary>
/// One pane, local or remote. Create and use it on the UI thread. Actions do not throw: a failure is shown through
/// <see cref="LastError"/>.
/// </summary>
public sealed partial class BrowserModel(IFileSystem fileSystem) : ObservableObject
{
    private readonly Stack<string> _back = new();
    private readonly Stack<string> _forward = new();
    private int _generation;

    public IFileSystem FileSystem { get; } = fileSystem;

    /// <summary>The open directory. Empty until <see cref="LoadAsync"/> succeeds.</summary>
    public string Path
    {
        get;
        private set
        {
            SetProperty(ref field, value);
            RaisePropertyChanged(nameof(Breadcrumbs));
            RaisePropertyChanged(nameof(CanGoUp));
        }
    } = "";

    /// <summary>Everything in the directory, unsorted.</summary>
    public IReadOnlyList<FileEntry> Entries
    {
        get;
        private set
        {
            SetProperty(ref field, value);
            UpdateVisible();
        }
    } = [];

    /// <summary>What the list shows: hidden files and the filter applied, then sorted.</summary>
    public IReadOnlyList<FileEntry> VisibleEntries
    {
        get;
        private set => SetProperty(ref field, value);
    } = [];

    public BrowserSort Sort
    {
        get;
        set
        {
            SetProperty(ref field, value);
            UpdateVisible();
        }
    } = new();

    public bool ShowHidden
    {
        get;
        private set
        {
            SetProperty(ref field, value);
            UpdateVisible();
        }
    }

    public string FilterText
    {
        get;
        set
        {
            SetProperty(ref field, value);
            UpdateVisible();
        }
    } = "";

    /// <summary>The paths of the selected entries. The view writes it when the user selects.</summary>
    public IReadOnlySet<string> Selection
    {
        get;
        set => SetProperty(ref field, value);
    } = new HashSet<string>();

    /// <summary>In the order of the list.</summary>
    public IReadOnlyList<FileEntry> SelectedEntries => [.. Entries.Where(entry => Selection.Contains(entry.Path)).Order(Sort)];

    public bool IsLoading
    {
        get;
        private set => SetProperty(ref field, value);
    }

    /// <summary>The last failure. The next action that works clears it, and the view may.</summary>
    public FileException? LastError
    {
        get;
        set => SetProperty(ref field, value);
    }

    public bool IsEditingPath
    {
        get;
        private set => SetProperty(ref field, value);
    }

    /// <summary>The text of the path field while it is edited.</summary>
    public string EditablePath
    {
        get;
        set => SetProperty(ref field, value);
    } = "";

    public IReadOnlyList<Breadcrumb> Breadcrumbs => Path.Length == 0 ? [] : FileSystem.GetBreadcrumbs(Path);

    public bool CanGoBack => _back.Count > 0;

    public bool CanGoForward => _forward.Count > 0;

    public bool CanGoUp => Path.Length > 0 && FileSystem.GetParent(Path) != Path;

    /// <summary>Opens the home directory.</summary>
    public async Task LoadAsync()
    {
        try
        {
            await NavigateAsync(await FileSystem.GetHomeAsync(CancellationToken.None));
        }
        catch (FileException exception)
        {
            LastError = exception;
        }
    }

    /// <summary>False when it failed; the pane then stays where it was.</summary>
    public Task<bool> NavigateAsync(string path) => GoAsync(path, () =>
    {
        _back.Push(Path);
        _forward.Clear();
    });

    public async Task GoBackAsync()
    {
        if (_back.TryPeek(out var previous))
        {
            await GoAsync(previous, () => _forward.Push(Path), () => _back.Pop());
        }
    }

    public async Task GoForwardAsync()
    {
        if (_forward.TryPeek(out var next))
        {
            await GoAsync(next, () => _back.Push(Path), () => _forward.Pop());
        }
    }

    public Task GoUpAsync() => CanGoUp ? NavigateAsync(FileSystem.GetParent(Path)) : Task.CompletedTask;

    /// <summary>Lists the directory again. Entries that still exist stay selected.</summary>
    public Task RefreshAsync() => Path.Length > 0 ? GoAsync(Path, () => { }) : Task.CompletedTask;

    public void BeginEditingPath()
    {
        EditablePath = Path;
        IsEditingPath = true;
    }

    public void CancelEditingPath()
    {
        IsEditingPath = false;
        EditablePath = Path;
    }

    /// <summary>Opens the typed path. When that fails it stays editable.</summary>
    public async Task<bool> CommitEditedPathAsync()
    {
        if (!await NavigateAsync(EditablePath))
        {
            return false;
        }

        IsEditingPath = false;
        return true;
    }

    /// <param name="target">Any form the user may type.</param>
    /// <param name="moved">Runs before the path changes, when it does.</param>
    /// <param name="arrived">Runs when the directory was listed.</param>
    private async Task<bool> GoAsync(string target, Action moved, Action? arrived = null)
    {
        var generation = ++_generation;
        IsLoading = true;
        try
        {
            var path = await FileSystem.CanonicalizeAsync(target, CancellationToken.None);
            var entries = await FileSystem.ListAsync(path, CancellationToken.None);
            if (generation != _generation)
            {
                return false; // a newer navigation won
            }

            arrived?.Invoke();
            Show(path, entries, moved);
            return true;
        }
        catch (FileException exception)
        {
            if (generation == _generation)
            {
                LastError = exception;
            }

            return false;
        }
        finally
        {
            if (generation == _generation)
            {
                IsLoading = false;
            }
        }
    }

    private void Show(string path, IReadOnlyList<FileEntry> entries, Action moved)
    {
        if (path != Path)
        {
            if (Path.Length > 0)
            {
                moved();
            }

            Path = path;
            EditablePath = path;
            Selection = new HashSet<string>();
        }
        else
        {
            Selection = entries.Select(entry => entry.Path).Where(Selection.Contains).ToHashSet();
        }

        Entries = entries;
        LastError = null;
        RaisePropertyChanged(nameof(CanGoBack));
        RaisePropertyChanged(nameof(CanGoForward));
    }

    private void UpdateVisible()
    {
        var filter = FilterText.Trim();
        var compare = CultureInfo.CurrentCulture.CompareInfo;
        VisibleEntries =
        [
            .. Entries.Where(entry => (ShowHidden || !entry.IsHidden)
                && (filter.Length == 0
                    || compare.IndexOf(entry.Name, filter, CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace) >= 0)).Order(Sort),
        ];
    }
}
