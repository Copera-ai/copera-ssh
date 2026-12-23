using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Sftp;
using CoperaSSH.Ssh;
using TransferRequest = CoperaSSH.Sftp.TransferRequest;

namespace CoperaSSH.Desktop;

/// <summary>The SFTP tab: two panes, what can be done in them, and the transfers. It lives as long as the window.</summary>
public sealed class SftpModel : IAsyncDisposable
{
    private readonly MainModel _main;
    private bool _isStarted;

    internal SftpModel(MainModel main, IConnectionOwner connections)
    {
        (_main, Connections) = (main, connections);
        Transfers = new TransferList(main.Services.Dialogs);
        Transfers.Ended += RefreshDestination;
        (Left, Right) = (new SftpPane(this, isLeft: true), new SftpPane(this, isLeft: false));
    }

    public SftpPane Left { get; }

    public SftpPane Right { get; }

    public TransferList Transfers { get; }

    internal IConnectionOwner Connections { get; }

    internal IFileSystem LocalFiles => _main.Services.LocalFiles;

    internal Func<ISftpConnection, IFileSystem> OpenFiles => _main.Services.OpenFiles;

    public SftpPane Other(SftpPane pane) => pane == Left ? Right : Left;

    /// <summary>The first time the tab shows: this PC at the left.</summary>
    public async Task StartAsync()
    {
        if (!_isStarted)
        {
            _isStarted = true;
            if (Left.IsEmpty)
            {
                await Left.OpenLocalAsync();
            }
        }
    }

    /// <summary>"Connect with SFTP" of a host: in the right pane, unless that shows this PC and the left one does not.</summary>
    public async Task OpenHostAsync(ItemId hostId)
    {
        if (_main.Snapshot.Find<Host>(hostId) is not { } host)
        {
            return;
        }

        _main.Tabs.Selection = TabSelection.Sftp;
        await StartAsync();
        await ConnectAsync(Right.IsLocal && !Left.IsLocal ? Left : Right, host);
    }

    /// <summary>The hosts of the vault on screen, for the pane's picker.</summary>
    public IReadOnlyList<CardModel> FindHosts(string query) =>
    [
        .. HostQuery.Search(_main.Snapshot.Hosts, query, int.MaxValue)
            .OrderBy(host => host.DisplayName, StringComparer.CurrentCultureIgnoreCase)
            .Select(host => CardModel.For(host, _main.Snapshot)),
    ];

    public Task PickAsync(SftpPane pane, ItemId hostId)
    {
        ArgumentNullException.ThrowIfNull(pane);
        return _main.Snapshot.Find<Host>(hostId) is { } host ? ConnectAsync(pane, host) : Task.CompletedTask;
    }

    /// <summary>Whether a menu item or shortcut works now.</summary>
    public bool IsEnabled(SftpPane pane, BrowserAction action)
    {
        ArgumentNullException.ThrowIfNull(pane);
        return action == BrowserAction.Close ? !pane.IsEmpty
            : pane.Browser is { } browser && browser.IsEnabled(action) && (action != BrowserAction.CopyToTarget || CanCopyFrom(pane));
    }

    public async Task RunAsync(SftpPane pane, BrowserAction action)
    {
        ArgumentNullException.ThrowIfNull(pane);
        if (!IsEnabled(pane, action))
        {
            return;
        }

        if (action == BrowserAction.Close)
        {
            pane.Close();
            return;
        }

        var browser = pane.Browser!;
        switch (action)
        {
            case BrowserAction.Open:
                await OpenAsync(pane, browser.SelectedEntries[0]);
                break;
            case BrowserAction.CopyToTarget:
                browser.CopySelection(Other(pane).Browser!, Transfers.Manager);
                break;
            case BrowserAction.Rename:
                pane.BeginRename();
                break;
            case BrowserAction.Delete:
                await DeleteAsync(browser, pane.IsLocal ? "this PC" : pane.Title);
                break;
            case BrowserAction.Refresh:
                await browser.RefreshAsync();
                break;
            case BrowserAction.NewFolder:
                if (await _main.Services.Dialogs.AskTextAsync("New folder", "Name", browser.SuggestedNewFolderName, "Create") is { } name)
                {
                    await browser.CreateFolderAsync(name);
                }

                break;
            case BrowserAction.EditPermissions:
                var entry = browser.SelectedEntries[0];
                if (await _main.Services.Dialogs.AskPermissionsAsync(entry.Name, entry.Permissions!.Value) is { } mode && mode != entry.Permissions)
                {
                    await browser.SetPermissionsAsync(entry, mode);
                }

                break;
            case BrowserAction.ToggleHiddenFiles:
                browser.ToggleHiddenFiles();
                break;
            case BrowserAction.SelectAll:
                browser.SelectAll();
                break;
        }
    }

    /// <summary>A double click: a folder opens here, a file of this PC in its app, a file of a server is copied to the other pane.</summary>
    public async Task OpenAsync(SftpPane pane, FileEntry entry)
    {
        ArgumentNullException.ThrowIfNull(pane);
        ArgumentNullException.ThrowIfNull(entry);
        if (pane.Browser is not { } browser || entry.IsNavigable)
        {
            await (pane.Browser?.OpenAsync(entry) ?? Task.CompletedTask);
        }
        else if (!browser.FileSystem.IsRemote)
        {
            if (!_main.Services.Shell.OpenFile(entry.Path))
            {
                pane.Notice = $"Windows could not open “{entry.Name}”.";
            }
        }
        else if (Other(pane) is { IsLocal: true } target)
        {
            Copy(pane, [entry.Path], target, folder: null);
        }
        else
        {
            pane.Notice = $"Open this PC in the other pane to download “{entry.Name}”.";
        }
    }

    /// <summary>Files dropped on a pane.</summary>
    /// <param name="source">The pane they come from; <c>null</c> for files of this PC dragged from another app.</param>
    /// <param name="paths">In the form of the source.</param>
    /// <param name="target">Where they were dropped.</param>
    /// <param name="folder">The folder under the pointer; <c>null</c> for the one that is open.</param>
    public void Copy(SftpPane? source, IReadOnlyList<string> paths, SftpPane target, string? folder)
    {
        ArgumentNullException.ThrowIfNull(paths);
        ArgumentNullException.ThrowIfNull(target);
        if (target.Browser is not { Path.Length: > 0 } destination || (source is not null && source.Browser is null) || !CanDrop(source, target, folder))
        {
            return;
        }

        var files = source?.Browser?.FileSystem ?? LocalFiles;
        foreach (var path in paths)
        {
            Transfers.Manager.Enqueue(new TransferRequest(files, path, destination.FileSystem, folder ?? destination.Path));
        }
    }

    /// <summary>Within one pane only another folder makes sense.</summary>
    public static bool CanDrop(SftpPane? source, SftpPane target, string? folder)
    {
        ArgumentNullException.ThrowIfNull(target);
        return target.Browser is not null && (source != target || folder is not null);
    }

    /// <summary>Stops the transfers and ends the connections.</summary>
    public async ValueTask DisposeAsync()
    {
        Left.Close();
        Right.Close();
        await Task.WhenAll(Left.Ending, Right.Ending);
        await Transfers.DisposeAsync();
    }

    private static Task ConnectAsync(SftpPane pane, Host host) =>
        pane.ConnectAsync(new SessionTarget.SavedHost(host.VaultId, host.Id), host.DisplayName);

    private bool CanCopyFrom(SftpPane pane) => Other(pane).Browser is { Path.Length: > 0 };

    private async Task DeleteAsync(BrowserModel browser, string place)
    {
        const int MaxNames = 5;
        if (browser.RequestDelete() is not { } confirmation)
        {
            return;
        }

        var names = confirmation.Entries.Count == 1
            ? ""
            : "\n\n" + string.Join('\n', confirmation.Entries.Take(MaxNames).Select(entry => entry.Name))
                + (confirmation.Entries.Count > MaxNames ? $"\nand {confirmation.Entries.Count - MaxNames} more" : "");
        var request = new ConfirmRequest($"{confirmation.Title[..^1]} on {place}?", confirmation.Message + names, "Delete") { IsDestructive = true };
        if (await _main.Services.Dialogs.AskAsync(request) == DialogChoice.Primary)
        {
            await browser.DeleteAsync(confirmation);
        }
    }

    /// <summary>Shows what changed, also when the other pane has the same folder open over a connection of its own.</summary>
    private void RefreshDestination(TransferProgress transfer)
    {
        if (transfer.Failure?.Error == FileError.ConnectionLost)
        {
            return;
        }

        SftpPane[] panes = [Left, Right];
        var (files, folder) = (transfer.Request.Destination, transfer.Request.DestinationDirectory);
        var target = panes.FirstOrDefault(pane => pane.Browser?.FileSystem == files)?.Target;
        foreach (var browser in panes.Where(pane => pane.Browser?.Path == folder
            && (pane.Browser.FileSystem.IsSameAs(files) || (target is not null && pane.Target == target))).Select(pane => pane.Browser!))
        {
            _ = browser.RefreshAsync();
        }
    }
}
