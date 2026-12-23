using CoperaSSH.Core;

namespace CoperaSSH.Desktop.Tests;

public sealed class CommandTests
{
    [Fact]
    public void Shortcuts_move_between_tabs_and_close_only_sessions() => Bench.Run(bench =>
    {
        var tabs = bench.Main.Tabs;
        bool Press(string shortcut) => AppCommands.Run(bench.Main, shortcut);

        Assert.False(Press("ctrl+w"));
        Assert.True(bench.Main.QuickConnect("one.example.com"));
        Assert.True(bench.Main.QuickConnect("two.example.com"));
        Assert.True(Press("ctrl+tab"));
        Assert.Equal(TabSelection.Vaults, tabs.Selection);
        Assert.True(Press("ctrl+shift+tab"));
        Assert.Equal("two.example.com", tabs.SelectedTab?.Title);
        Assert.True(Press("ctrl+3"));
        Assert.Equal("one.example.com", tabs.SelectedTab?.Title);
        Assert.True(Press("ctrl+w"));
        Assert.Equal("two.example.com", Assert.Single(tabs.Tabs).Title);

        Assert.True(Press("ctrl+,"));
        Assert.Equal((TabSelection.Vaults, VaultSection.Settings), (tabs.Selection, bench.Main.Section));
        var asked = false;
        bench.Main.SearchFocusRequested += (_, _) => asked = true;
        Assert.True(Press("ctrl+k"));
        Assert.True(asked);
        Assert.False(Press("ctrl+z"));
        return Task.CompletedTask;
    });
}
