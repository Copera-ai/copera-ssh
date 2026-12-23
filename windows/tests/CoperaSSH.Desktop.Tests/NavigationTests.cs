using CoperaSSH.Core;

namespace CoperaSSH.Desktop.Tests;

public sealed class NavigationTests
{
    [Fact]
    public void The_top_shows_root_groups_and_every_host() => Bench.Run(
        bench =>
        {
            Assert.Equal(["Home Lab", "Staging", "Production"], bench.Main.HostSections[0].Select(card => card.Title));
            Assert.Equal(10, bench.Main.HostSections[1].Count);
            Assert.Empty(bench.Main.Path);
            Assert.Equal(EmptyState.None, bench.Main.EmptyState);
            return Task.CompletedTask;
        },
        demo: true);

    [Fact]
    public void Clicking_a_group_opens_it_and_the_path_leads_back() => Bench.Run(
        bench =>
        {
            bench.Main.Click(bench.Main.HostSections[0].Single(card => card.Title == "Production"));
            Assert.Equal(["Web", "Databases"], bench.Main.HostSections[0].Select(card => card.Title));
            Assert.Equal(["All hosts", "Production"], bench.Main.Path.Select(crumb => crumb.Title));
            Assert.Null(bench.Main.Panel);

            bench.Main.Navigate(bench.Main.Path[0].GroupId);
            Assert.Null(bench.Main.Location);
            return Task.CompletedTask;
        },
        demo: true);

    [Fact]
    public void A_click_on_a_host_shows_it_only_while_the_panel_is_open() => Bench.Run(
        bench =>
        {
            var cards = bench.Main.HostSections[1];
            bench.Main.Click(cards[0]);
            Assert.Null(bench.Main.Panel);
            Assert.Equal(cards[0].Id, bench.Main.Selection);

            bench.Main.OpenDetails(cards[0].Id);
            bench.Main.Click(cards[1]);
            Assert.Equal(cards[1].Id, bench.Main.Panel?.ItemId);

            bench.Main.ShowSection(VaultSection.Keychain);
            Assert.Null(bench.Main.Panel);
            return Task.CompletedTask;
        },
        demo: true);

    [Fact]
    public void Search_and_tags_filter_hosts_and_say_when_nothing_matches() => Bench.Run(
        async bench =>
        {
            bench.Main.TagFilter = "postgres";
            Assert.Equal(["db-replica", "db-primary"], bench.Main.HostSections[1].Select(card => card.Title));
            bench.Main.Search = "nothing-like-this";
            Assert.Equal(EmptyState.NoMatches, bench.Main.EmptyState);

            await bench.Main.DeleteTagAsync("postgres");
            Assert.Null(bench.Main.TagFilter);
            Assert.DoesNotContain("postgres", bench.Snapshot.Tags);
        },
        demo: true);

    [Fact]
    public void Renaming_the_tag_in_use_keeps_filtering_by_it() => Bench.Run(
        async bench =>
        {
            bench.Main.TagFilter = "home";
            bench.Dialogs.Text = "house";
            await bench.Main.RenameTagAsync("home");
            Assert.Equal("house", bench.Main.TagFilter);
            Assert.Equal(2, bench.Main.HostSections[1].Count);
        },
        demo: true);

    [Fact]
    public void Enter_in_the_search_connects_to_the_only_match_or_to_the_address_typed() => Bench.Run(
        bench =>
        {
            bench.Main.Search = "bastion";
            bench.Main.SubmitSearch();
            Assert.Equal("bastion", Assert.Single(bench.Main.Tabs.Tabs).DisplayTitle);

            bench.Main.Search = "ssh sam@new.example.com -p 2200";
            bench.Main.SubmitSearch();
            Assert.Equal("sam@new.example.com:2200", bench.Main.Tabs.Tabs[1].DisplayTitle);
            Assert.Equal("", bench.Main.Search);

            bench.Main.Search = "not an address";
            bench.Main.SubmitSearch();
            Assert.Equal(2, bench.Main.Tabs.Tabs.Count);
            Assert.Equal("not an address", bench.Main.Search);
            return Task.CompletedTask;
        },
        demo: true);

    [Fact]
    public void Switching_vaults_starts_at_its_top_without_filters() => Bench.Run(
        async bench =>
        {
            bench.Main.Navigate(bench.GroupNamed("Production").Id);
            bench.Main.Search = "api";
            await bench.Main.SwitchVaultAsync(bench.Main.OtherVaults.Single().Id);
            Assert.Equal("Shared Infra", bench.Snapshot.Vault.Name);
            Assert.Equal(["Edge"], bench.Main.HostSections[0].Select(card => card.Title));
            Assert.Equal("", bench.Main.Search);
            Assert.Equal("Personal", bench.Main.OtherVaults.Single().Name);
        },
        demo: true);

    [Fact]
    public void Layout_and_sort_are_remembered()
    {
        using var folder = new TemporaryFolder();
        var path = Path.Combine(folder.Path, "sub", "settings.json");
        Assert.True(new SettingsStore(path).Update(settings => settings with { Sort = ItemSort.NameAscending, Layout = CardLayout.List }));
        var read = new SettingsStore(path).Current;
        Assert.Equal((ItemSort.NameAscending, CardLayout.List), (read.Sort, read.Layout));

        File.WriteAllText(path, "{ broken");
        Assert.Equal(new AppSettings(), new SettingsStore(path).Current);
    }
}
