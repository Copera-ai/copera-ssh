using System.Globalization;
using CoperaSSH.Crypto;

namespace CoperaSSH.Core;

public enum TabKind
{
    Vaults,
    Sftp,
    Session,
}

/// <summary>What the window shows: one of the two fixed home tabs or a session tab.</summary>
public readonly record struct TabSelection(TabKind Kind, Guid SessionId = default)
{
    public static TabSelection Vaults { get; } = new(TabKind.Vaults);

    public static TabSelection Sftp { get; } = new(TabKind.Sftp);

    public static TabSelection Session(Guid id) => new(TabKind.Session, id);
}

/// <summary>Lifecycle of a session tab, as the tab bar draws it.</summary>
public enum SessionState
{
    Connecting,
    Connected,

    /// <summary>Dropped connection: reload glyph on the tab.</summary>
    Disconnected,
    Failed,
}

/// <summary>What a session tab is about.</summary>
public abstract record SessionTarget
{
    private SessionTarget()
    {
    }

    /// <summary>The <c>+</c> page: search hosts or tabs, recent sessions.</summary>
    public sealed record NewTab : SessionTarget;

    public sealed record SavedHost(ObjectId VaultId, ItemId HostId) : SessionTarget;

    public sealed record QuickConnect(QuickConnectTarget Target) : SessionTarget;
}

public sealed record SessionTab
{
    public Guid Id { get; init; } = Guid.NewGuid();

    public required SessionTarget Target { get; init; }

    /// <summary>Title derived from the host (<c>label (1)</c> for a second session).</summary>
    public required string Title { get; init; }

    /// <summary>Set by Rename; wins over <see cref="Title"/>.</summary>
    public string? CustomTitle { get; init; }

    public SessionState State { get; init; } = SessionState.Connecting;

    public DateTimeOffset OpenedAt { get; init; } = DateTimeOffset.UtcNow;

    public string DisplayTitle => CustomTitle.NonBlank() ?? Title;

    public bool IsNewTabPage => Target is SessionTarget.NewTab;
}

/// <summary>A host the user connected to, for the New-tab page's recent list.</summary>
public sealed record RecentSession(SessionTarget Target, string Title, DateTimeOffset Date);

/// <summary>
/// Tab bar state: fixed Vaults and SFTP tabs, then session tabs. Pure logic; the views and the session layer drive it.
/// </summary>
public sealed class SessionTabs : ObservableObject
{
    public const string NewTabTitle = "New Tab";

    private const int MaxRecents = 10;
    private const int LastTabNumber = 9;

    private IReadOnlyList<SessionTab> _tabs = [];
    private IReadOnlyList<RecentSession> _recents = [];
    private TabSelection _selection = TabSelection.Vaults;

    public IReadOnlyList<SessionTab> Tabs
    {
        get => _tabs;
        private set => SetProperty(ref _tabs, value);
    }

    /// <summary>Newest first, one per target, at most 10.</summary>
    public IReadOnlyList<RecentSession> Recents
    {
        get => _recents;
        private set => SetProperty(ref _recents, value);
    }

    public TabSelection Selection
    {
        get => _selection;
        set => SetProperty(ref _selection, value);
    }

    public SessionTab? SelectedTab => Selection.Kind == TabKind.Session ? Find(Selection.SessionId) : null;

    public SessionTab? Find(Guid id) => Tabs.FirstOrDefault(tab => tab.Id == id);

    /// <summary>
    /// Opens a connecting session. A second session with the same title becomes <c>title (1)</c>, then <c>(2)</c>, reusing
    /// the smallest free number.
    /// </summary>
    public Guid Open(SessionTarget target, string title, bool select = true)
    {
        var tab = new SessionTab { Target = target, Title = UniqueTitle(title) };
        Tabs = [.. Tabs, tab];
        RecordRecent(target, title);
        if (select)
        {
            Selection = TabSelection.Session(tab.Id);
        }

        return tab.Id;
    }

    /// <summary>Opens the New-tab page, reusing a blank one if there is one.</summary>
    public Guid OpenNewTabPage()
    {
        var page = Tabs.FirstOrDefault(tab => tab.IsNewTabPage);
        if (page is null)
        {
            page = new SessionTab { Target = new SessionTarget.NewTab(), Title = NewTabTitle, State = SessionState.Connected };
            Tabs = [.. Tabs, page];
        }

        Selection = TabSelection.Session(page.Id);
        return page.Id;
    }

    /// <summary>Turns a New-tab page into a session in place.</summary>
    public void Replace(Guid id, SessionTarget target, string title)
    {
        if (Find(id) is null)
        {
            return;
        }

        var unique = UniqueTitle(title, except: id);
        Update(id, tab => tab with { Target = target, Title = unique, CustomTitle = null, State = SessionState.Connecting });
        RecordRecent(target, title);
        Selection = TabSelection.Session(id);
    }

    /// <summary>Opens the same target again, right after the tab. <c>null</c> for a New-tab page or an unknown tab.</summary>
    public Guid? Duplicate(Guid id)
    {
        if (Find(id) is not { IsNewTabPage: false } tab)
        {
            return null;
        }

        var copy = new SessionTab { Target = tab.Target, Title = UniqueTitle(tab.Title) };
        Tabs = [.. Tabs.SelectMany(current => current.Id == id ? new[] { current, copy } : [current])];
        Selection = TabSelection.Session(copy.Id);
        return copy.Id;
    }

    /// <summary>A blank title goes back to the derived one.</summary>
    public void Rename(Guid id, string? title) => Update(id, tab => tab with { CustomTitle = title.NonBlank() });

    public void SetState(Guid id, SessionState state) => Update(id, tab => tab with { State = state });

    /// <summary>
    /// Closes a tab. If it was selected, the right neighbour becomes active, else the left one, else Vaults.
    /// </summary>
    public void Close(Guid id)
    {
        var index = Tabs.TakeWhile(tab => tab.Id != id).Count();
        if (index == Tabs.Count)
        {
            return;
        }

        Tabs = [.. Tabs.Where(tab => tab.Id != id)];
        if (Selection == TabSelection.Session(id))
        {
            Selection = Tabs.Count == 0 ? TabSelection.Vaults : TabSelection.Session(Tabs[Math.Min(index, Tabs.Count - 1)].Id);
        }
    }

    /// <summary>Closes the selected session tab. False on a home tab: there is nothing to close.</summary>
    public bool CloseSelected()
    {
        if (Selection.Kind != TabKind.Session)
        {
            return false;
        }

        Close(Selection.SessionId);
        return true;
    }

    /// <summary>
    /// The number shortcuts: 1 is Vaults, 2 is SFTP, 3 and up are the session tabs in order. 9 always picks the last tab.
    /// </summary>
    public void Select(int number)
    {
        TabSelection[] all = [TabSelection.Vaults, TabSelection.Sftp, .. Tabs.Select(tab => TabSelection.Session(tab.Id))];
        if (number == LastTabNumber)
        {
            Selection = all[^1];
        }
        else if (number >= 1 && number <= all.Length)
        {
            Selection = all[number - 1];
        }
    }

    /// <summary>Closes tabs, for example those of a host that was removed.</summary>
    public void CloseWhere(Func<SessionTab, bool> predicate)
    {
        foreach (var tab in Tabs.Where(predicate).ToList())
        {
            Close(tab.Id);
        }
    }

    /// <summary><c>name (3)</c> → <c>name</c>.</summary>
    internal static string BaseTitle(string title)
    {
        var open = title.LastIndexOf(" (", StringComparison.Ordinal);
        return open > 0 && title.EndsWith(')')
            && int.TryParse(title.AsSpan((open + 2)..^1), NumberStyles.None, CultureInfo.InvariantCulture, out _)
                ? title[..open]
                : title;
    }

    private string UniqueTitle(string title, Guid? except = null)
    {
        var name = BaseTitle(title);
        var used = Tabs.Where(tab => tab.Id != except).Select(tab => tab.Title).ToHashSet(StringComparer.Ordinal);
        return Enumerable.Range(0, used.Count + 1).Select(number => number == 0 ? name : $"{name} ({number})")
            .First(candidate => !used.Contains(candidate));
    }

    private void Update(Guid id, Func<SessionTab, SessionTab> update) =>
        Tabs = [.. Tabs.Select(tab => tab.Id == id ? update(tab) : tab)];

    private void RecordRecent(SessionTarget target, string title) => Recents =
    [
        new RecentSession(target, BaseTitle(title), DateTimeOffset.UtcNow),
        .. Recents.Where(recent => recent.Target != target).Take(MaxRecents - 1),
    ];
}
