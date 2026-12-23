using CoperaSSH.Core;

namespace CoperaSSH.Desktop;

public enum PaletteRowKind
{
    Host,
    Tab,
    Address,
}

/// <summary>A line of the New-tab page.</summary>
public sealed record PaletteRow(PaletteRowKind Kind, string Title, string Subtitle, Action Open);

public sealed record PaletteSection(string Title, IReadOnlyList<PaletteRow> Rows);

/// <summary>The page behind "+": recent sessions, and while typing the hosts, open tabs and address that match.</summary>
public sealed class NewTabModel(MainModel main, Guid tabId) : ObservableObject
{
    private const int MaxHosts = 12;

    private string _query = "";

    public string Query
    {
        get => _query;
        set
        {
            SetProperty(ref _query, value);
            Refresh();
        }
    }

    public IReadOnlyList<PaletteSection> Sections { get; private set => SetProperty(ref field, value); } = Recents(main, tabId);

    /// <summary>Enter opens the first row.</summary>
    public void Submit()
    {
        if (Sections.Count > 0)
        {
            Sections[0].Rows[0].Open();
        }
    }

    public void Refresh()
    {
        if (Query.NonBlank() is not { } text)
        {
            Sections = Recents(main, tabId);
            return;
        }

        var hosts = HostQuery.Search(main.Snapshot.Hosts, text, MaxHosts)
            .Select(host => new PaletteRow(PaletteRowKind.Host, host.DisplayName, HostQuery.Subtitle(host, main.Snapshot), () => main.Connect(host.Id, tabId)));
        var tabs = main.Tabs.Tabs.Where(tab => !tab.IsNewTabPage && tab.DisplayTitle.Contains(text, StringComparison.CurrentCultureIgnoreCase))
            .Select(tab => new PaletteRow(PaletteRowKind.Tab, tab.DisplayTitle, "Open tab", () =>
            {
                main.CloseTab(tabId);
                main.Tabs.Selection = TabSelection.Session(tab.Id);
            }));
        PaletteRow[] address = QuickConnectTarget.Parse(text) is { } target
            ? [new PaletteRow(PaletteRowKind.Address, target.Title, "Connect to this address", () => main.QuickConnect(text, tabId))]
            : [];
        List<PaletteSection> sections = [new("Hosts", [.. hosts]), new("Tabs", [.. tabs]), new("Quick connect", address)];
        if (text.Contains('@', StringComparison.Ordinal))
        {
            sections.Reverse(); // Clearly an address: Enter goes there.
        }

        Sections = [.. sections.Where(section => section.Rows.Count > 0)];
    }

    private static List<PaletteSection> Recents(MainModel main, Guid tabId)
    {
        var rows = main.Tabs.Recents.Select(recent => recent.Target switch
        {
            SessionTarget.SavedHost saved when main.Snapshot.Find<Host>(saved.HostId) is { } host =>
                new PaletteRow(PaletteRowKind.Host, host.DisplayName, HostQuery.Subtitle(host, main.Snapshot), () => main.Connect(host.Id, tabId)),
            SessionTarget.QuickConnect quick =>
                new PaletteRow(PaletteRowKind.Address, recent.Title, "ssh", () => main.OpenTarget(quick, recent.Title, tabId)),
            _ => null, // Removed, or in another vault.
        }).OfType<PaletteRow>().ToList();
        return rows.Count == 0 ? [] : [new PaletteSection("Recent sessions", rows)];
    }
}
