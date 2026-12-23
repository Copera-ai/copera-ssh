using System.ComponentModel;
using CoperaSSH.Core;
using CoperaSSH.Sftp;

namespace CoperaSSH.Desktop;

/// <summary>
/// One of the two panes: empty, connecting, or browsing this PC or a host. A change raises a change of every property; the
/// browser tells about its own.
/// </summary>
public sealed class SftpPane : ObservableObject
{
    private readonly SftpModel _sftp;
    private SftpConnector? _connector;
    private bool _isLost;

    internal SftpPane(SftpModel sftp, bool isLeft) => (_sftp, IsLeft) = (sftp, isLeft);

    public bool IsLeft { get; }

    /// <summary>The host; <c>null</c> for this PC and for an empty pane.</summary>
    public SessionTarget? Target { get; private set; }

    public string Title { get; private set; } = "";

    /// <summary>Set while connecting.</summary>
    public IConnectionScreen? Connection => Browser is null ? _connector : null;

    /// <summary>Set while browsing.</summary>
    public BrowserModel? Browser { get; private set; }

    public bool IsEmpty => _connector is null && Browser is null;

    public bool IsLocal => Browser is { FileSystem.IsRemote: false };

    /// <summary>The list of hosts to choose from covers the pane.</summary>
    public bool IsPicking
    {
        get;
        set
        {
            field = value;
            Changed();
        }
    }

    /// <summary>Something to tell that is not a failure of the browser.</summary>
    public string? Notice
    {
        get;
        internal set
        {
            field = value;
            Changed();
        }
    }

    /// <summary>What the bar at the bottom says; <c>null</c> hides it.</summary>
    public string? Message => _isLost ? "The connection was lost." : Notice ?? Browser?.LastError?.Message;

    /// <summary>Only connecting again helps.</summary>
    public bool IsConnectionLost => _isLost || Browser?.LastError?.Error == FileError.ConnectionLost;

    /// <summary>The path of the entry whose name is being edited.</summary>
    public string? Renaming
    {
        get;
        private set
        {
            field = value;
            Changed();
        }
    }

    public Task OpenLocalAsync()
    {
        Clear();
        Title = "This PC";
        return BrowseAsync(_sftp.LocalFiles, before: null);
    }

    /// <summary>Opens a connection of the pane's own.</summary>
    public Task ConnectAsync(SessionTarget target, string title) => ConnectAsync(target, title, before: null);

    /// <summary>After a lost connection: the same host, and the same folder if it is still there.</summary>
    public Task ReconnectAsync() => Target is { } target ? ConnectAsync(target, Title, Browser) : Task.CompletedTask;

    public void DismissMessage()
    {
        if (Browser is { } browser)
        {
            browser.LastError = null;
        }

        Notice = null;
    }

    public void BeginRename()
    {
        if (Browser?.SelectedEntries is [var entry])
        {
            Renaming = entry.Path;
        }
    }

    public void CancelRename() => Renaming = null;

    /// <summary>Does nothing when the renaming was already ended, as losing the focus after Enter would.</summary>
    public async Task CommitRenameAsync(string name)
    {
        var entry = Browser?.Entries.FirstOrDefault(entry => entry.Path == Renaming);
        Renaming = null;
        if (entry is not null)
        {
            await Browser!.RenameAsync(entry, name);
        }
    }

    /// <summary>Ends the connection and what it was copying, and empties the pane.</summary>
    public void Close() => Clear();

    /// <summary>What still runs of the connections this pane had.</summary>
    internal Task Ending { get; private set; } = Task.CompletedTask;

    private Task ConnectAsync(SessionTarget target, string title, BrowserModel? before)
    {
        Clear();
        (Target, Title) = (target, title);
        var connector = new SftpConnector(target, title, _sftp.Connections, _sftp.OpenFiles, Close);
        connector.Opened += files => _ = BrowseAsync(files, before);
        connector.Lost += () =>
        {
            _isLost = true;
            Changed();
        };
        _connector = connector;
        Changed();
        return connector.StartAsync();
    }

    /// <param name="files">What to browse.</param>
    /// <param name="before">The browser of the lost connection, to go on where it was.</param>
    private async Task BrowseAsync(IFileSystem files, BrowserModel? before)
    {
        var browser = new BrowserModel(files) { Sort = before?.Sort ?? new BrowserSort() };
        if (before is { ShowHidden: true })
        {
            browser.ToggleHiddenFiles();
        }

        browser.PropertyChanged += OnBrowserChanged;
        Browser = browser;
        Changed();
        if (before?.Path.NonBlank() is not { } path || !await browser.NavigateAsync(path))
        {
            await browser.LoadAsync();
        }
    }

    private void Clear()
    {
        var (connector, browser) = (_connector, Browser);
        if (browser is not null)
        {
            browser.PropertyChanged -= OnBrowserChanged;
        }

        (_connector, Browser, Target, Title, _isLost) = (null, null, null, "", false);
        (IsPicking, Notice, Renaming) = (false, null, null);
        Ending = Task.WhenAll(Ending, EndAsync(connector, browser));
    }

    /// <summary>The transfers stop first: they remove their half-written files over the same connection.</summary>
    private async Task EndAsync(SftpConnector? connector, BrowserModel? browser)
    {
        if (connector is not null)
        {
            if (browser is not null)
            {
                await _sftp.Transfers.StopAsync(browser.FileSystem);
            }

            await connector.CloseAsync();
        }
    }

    private void OnBrowserChanged(object? sender, PropertyChangedEventArgs change)
    {
        if (change.PropertyName == nameof(BrowserModel.LastError))
        {
            Changed();
        }
    }

    private void Changed() => RaisePropertyChanged("");
}
