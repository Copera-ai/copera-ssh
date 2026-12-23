using CoperaSSH.Crypto;

namespace CoperaSSH.Core.Tests;

public class SessionTabsTests
{
    private readonly SessionTabs _tabs = new();

    [Fact]
    public void Opening_selects_and_numbers_repeated_titles()
    {
        Assert.Equal(TabSelection.Vaults, _tabs.Selection);
        Assert.Null(_tabs.SelectedTab);
        var first = Open("Web");
        var second = Open("Web");
        Open("Web (7)");
        Assert.Equal(["Web", "Web (1)", "Web (2)"], Titles());
        _tabs.Close(second);
        Assert.Equal("Web (1)", _tabs.Find(Open("Web"))!.Title);
        var background = _tabs.Open(NewTarget(), "DB", select: false);
        Assert.NotEqual(background, _tabs.Selection.SessionId);
        Assert.Equal(SessionState.Connecting, _tabs.Find(first)!.State);
    }

    [Theory]
    [InlineData("Web (3)", "Web")]
    [InlineData("Web", "Web")]
    [InlineData("Web(3)", "Web(3)")]
    [InlineData("Web (x)", "Web (x)")]
    [InlineData("Web ()", "Web ()")]
    [InlineData("(3)", "(3)")]
    public void Base_title_drops_only_a_number(string title, string expected) => Assert.Equal(expected, SessionTabs.BaseTitle(title));

    [Fact]
    public void Closing_selects_the_right_then_the_left_neighbour_then_vaults()
    {
        Guid a = Open("A"), b = Open("B"), c = Open("C");
        _tabs.Selection = TabSelection.Session(b);
        _tabs.Close(b);
        Assert.Equal(TabSelection.Session(c), _tabs.Selection);
        Assert.True(_tabs.CloseSelected());
        Assert.Equal(TabSelection.Session(a), _tabs.Selection);
        _tabs.Selection = TabSelection.Sftp;
        Assert.False(_tabs.CloseSelected());
        _tabs.Close(a);
        _tabs.Close(Guid.NewGuid());
        Assert.Equal(TabSelection.Sftp, _tabs.Selection);
        Open("D");
        _tabs.CloseSelected();
        Assert.Equal(TabSelection.Vaults, _tabs.Selection);
    }

    [Fact]
    public void Number_shortcuts()
    {
        _tabs.Select(9);
        Assert.Equal(TabSelection.Sftp, _tabs.Selection);
        Guid a = Open("A"), b = Open("B"), c = Open("C");
        foreach (var (number, expected) in new[]
        {
            (1, TabSelection.Vaults), (2, TabSelection.Sftp), (3, TabSelection.Session(a)), (4, TabSelection.Session(b)),
            (9, TabSelection.Session(c)), (8, TabSelection.Session(c)), (0, TabSelection.Session(c)),
        })
        {
            _tabs.Select(number);
            Assert.Equal(expected, _tabs.Selection);
        }
    }

    [Fact]
    public void Duplicating_inserts_after_the_source()
    {
        Guid web = Open("Web"), db = Open("DB");
        var copy = _tabs.Duplicate(web)!.Value;
        Assert.Equal([web, copy, db], _tabs.Tabs.Select(tab => tab.Id));
        Assert.Equal(("Web (1)", _tabs.Find(web)!.Target), (_tabs.Find(copy)!.Title, _tabs.Find(copy)!.Target));
        Assert.Equal(TabSelection.Session(copy), _tabs.Selection);
        Assert.Equal("Web (2)", _tabs.Find(_tabs.Duplicate(copy)!.Value)!.Title);
        Assert.Null(_tabs.Duplicate(_tabs.OpenNewTabPage()));
        Assert.Null(_tabs.Duplicate(Guid.NewGuid()));
    }

    [Fact]
    public void Renaming_wins_until_it_is_blank()
    {
        var id = Open("Web");
        _tabs.Rename(id, "  Production shell ");
        Assert.Equal("Production shell", _tabs.Find(id)!.DisplayTitle);
        _tabs.Rename(id, "   ");
        Assert.Equal("Web", _tabs.Find(id)!.DisplayTitle);
        _tabs.SetState(id, SessionState.Disconnected);
        Assert.Equal(SessionState.Disconnected, _tabs.SelectedTab!.State);
    }

    [Fact]
    public void The_new_tab_page_is_reused_and_becomes_a_session()
    {
        Open("Web");
        var page = _tabs.OpenNewTabPage();
        _tabs.Select(1);
        Assert.Equal(page, _tabs.OpenNewTabPage());
        _tabs.Rename(page, "Scratch");
        var target = NewTarget();
        _tabs.Replace(page, target, "Web");
        var tab = _tabs.Find(page)!;
        Assert.Equal((target, "Web (1)", null, SessionState.Connecting), (tab.Target, tab.Title, tab.CustomTitle, tab.State));
        _tabs.Replace(page, target, "Web (1)");
        Assert.Equal(["Web", "Web (1)"], Titles());
        Assert.Equal(target, _tabs.Recents[0].Target);
        Assert.NotEqual(page, _tabs.OpenNewTabPage());
    }

    [Fact]
    public void Recents_are_capped_and_listed_once()
    {
        var repeated = new SessionTarget.QuickConnect(new QuickConnectTarget("198.51.100.9"));
        _tabs.Open(repeated, "Repeated (2)");
        for (var index = 0; index < 12; index++)
        {
            Open($"Host {index}");
        }

        Assert.Equal(10, _tabs.Recents.Count);
        Assert.DoesNotContain(_tabs.Recents, recent => recent.Target == repeated);
        _tabs.Open(repeated, "Repeated");
        _tabs.Open(repeated with { }, "Repeated (1)");
        Assert.Equal("Repeated", Assert.Single(_tabs.Recents, recent => recent.Target == repeated).Title);
        Assert.Equal(10, _tabs.Recents.Count);
    }

    [Fact]
    public void Tabs_of_a_removed_host_close()
    {
        var gone = NewTarget();
        _tabs.Open(gone, "Gone");
        var kept = Open("Kept");
        _tabs.Open(gone, "Gone");
        _tabs.CloseWhere(tab => tab.Target == gone);
        Assert.Equal([kept], _tabs.Tabs.Select(tab => tab.Id));
        Assert.Equal(TabSelection.Session(kept), _tabs.Selection);
    }

    private static SessionTarget.SavedHost NewTarget() => new(ObjectId.NewId(), ItemId.NewId());

    private Guid Open(string title) => _tabs.Open(NewTarget(), title);

    private IEnumerable<string> Titles() => _tabs.Tabs.Select(tab => tab.Title);
}
