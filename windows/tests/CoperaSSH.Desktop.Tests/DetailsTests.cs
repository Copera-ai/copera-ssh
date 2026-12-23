using CoperaSSH.Core;

namespace CoperaSSH.Desktop.Tests;

public sealed class DetailsTests
{
    [Fact]
    public void A_new_host_is_saved_with_its_first_character() => Bench.Run(async bench =>
    {
        Assert.Equal(EmptyState.NoHosts, bench.Main.EmptyState);
        bench.Main.StartNewHost();
        var details = Assert.IsType<HostDetailsModel>(bench.Main.Panel);
        Assert.Equal("New Host", details.Title);
        details.Label = "too early";
        Assert.Empty(bench.Snapshot.Hosts);

        details.Address = "a";
        details.Address = "app.example.com";
        Assert.Same(details, bench.Main.Panel);
        Assert.Equal("Host Details", details.Title);
        Assert.Equal(details.ItemId, bench.Main.Selection);
        await bench.Main.SaveAsync();
        Assert.Equal("app.example.com", Assert.Single((await bench.Vaults.GetSnapshotAsync(bench.Vault)).Hosts).Address);
        Assert.Equal(SaveStatus.Saved, details.Status);
    });

    [Fact]
    public void A_new_host_goes_into_the_group_on_screen() => Bench.Run(
        bench =>
        {
            var group = bench.GroupNamed("Staging");
            bench.Main.Navigate(group.Id);
            bench.Main.StartNewHost();
            var details = (HostDetailsModel)bench.Main.Panel!;
            details.Address = "new.example.com";
            Assert.Equal(group.Id, bench.HostNamed("new.example.com").ParentId);
            Assert.Equal("Staging", details.ParentPath);
            Assert.Equal("deploy (from Staging)", details.UsernamePlaceholder);
            return Task.CompletedTask;
        },
        demo: true);

    [Fact]
    public void Inherited_settings_say_where_they_come_from_and_never_show_a_password() => Bench.Run(
        async bench =>
        {
            await bench.AddAsync(bench.GroupNamed("Production") with { Password = "group-password" });
            bench.Main.OpenDetails(bench.HostNamed("db-primary").Id);
            var details = (HostDetailsModel)bench.Main.Panel!;
            Assert.Equal("2222 (from Databases)", details.PortPlaceholder);
            Assert.Equal("ops (from Production)", details.UsernamePlaceholder);
            Assert.Equal("•••• (from Production)", details.PasswordPlaceholder);
            Assert.Equal("deploy-ed25519 (from Production)", details.Keys[0].Title);
            Assert.Null(details.KeyId);
        },
        demo: true);

    [Fact]
    public void A_space_being_typed_survives_a_save_that_trims() => Bench.Run(async bench =>
    {
        var host = await bench.AddAsync(new Host { VaultId = bench.Vault, Address = "app.example.com" });
        bench.Main.OpenDetails(host.Id);
        var details = (HostDetailsModel)bench.Main.Panel!;
        details.Label = "web ";
        await bench.Main.SaveAsync();
        await bench.Vaults.SaveAsync(bench.Snapshot.Hosts.Single() with { Label = "web" });
        await bench.Main.Store.ReloadAsync();
        Assert.Equal("web ", details.Label);

        await bench.Vaults.SaveAsync(bench.Snapshot.Hosts.Single() with { Label = "changed elsewhere" });
        await bench.Main.Store.ReloadAsync();
        Assert.Equal("changed elsewhere", details.Label);
    });

    [Theory]
    [InlineData("2222", 2222, "")]
    [InlineData("", null, "")]
    [InlineData("70000", null, "A number from 1 to 65535")]
    [InlineData("ssh", null, "A number from 1 to 65535")]
    public void A_port_is_a_number_in_range(string text, int? port, string error) => Bench.Run(async bench =>
    {
        var host = await bench.AddAsync(new Host { VaultId = bench.Vault, Address = "app.example.com", Port = 22 });
        bench.Main.OpenDetails(host.Id);
        var details = (HostDetailsModel)bench.Main.Panel!;
        details.PortText = text;
        Assert.Equal(port, bench.HostNamed("app.example.com").Port);
        Assert.Equal((text, error), (details.PortText, details.PortError));
    });

    [Fact]
    public void A_parent_is_chosen_by_name_or_created_and_never_makes_a_cycle() => Bench.Run(
        async bench =>
        {
            bench.Main.OpenDetails(bench.GroupNamed("Production").Id);
            var group = (GroupDetailsModel)bench.Main.Panel!;
            Assert.Equal(["Home Lab", "Staging"], group.FindGroups("").Select(choice => choice.Name));

            bench.Main.OpenDetails(bench.HostNamed("bastion").Id);
            var host = (HostDetailsModel)bench.Main.Panel!;
            await host.SetParentAsync("staging");
            Assert.Equal("Staging", host.ParentPath);
            await host.SetParentAsync("Brand New");
            Assert.Equal("Brand New", host.ParentPath);
            Assert.Same(host, bench.Main.Panel);
            host.SetParent(null);
            Assert.False(host.HasParent);
        },
        demo: true);

    [Fact]
    public void Tags_and_theme() => Bench.Run(
        bench =>
        {
            bench.Main.OpenDetails(bench.HostNamed("nas").Id);
            var details = (HostDetailsModel)bench.Main.Panel!;
            Assert.Equal("Nord", details.Theme.Name);
            details.Theme = TerminalTheme.Dracula;
            Assert.Null(bench.HostNamed("nas").TerminalTheme);
            details.AddTag(" backup ");
            details.AddTag("backup");
            details.RemoveTag("home");
            Assert.Equal(["backup"], details.Tags);
            Assert.Equal(["postgres"], details.FindTags("post"));
            return Task.CompletedTask;
        },
        demo: true);

    [Fact]
    public void The_panel_closes_when_its_item_is_removed() => Bench.Run(
        async bench =>
        {
            var host = bench.HostNamed("nas");
            bench.Main.OpenDetails(host.Id);
            bench.Dialogs.Answer = DialogChoice.Cancel;
            await bench.Main.RemoveAsync(host.Id);
            Assert.NotNull(bench.Main.Panel);

            bench.Dialogs.Answer = DialogChoice.Primary;
            await bench.Main.RemoveAsync(host.Id);
            Assert.Null(bench.Main.Panel);
            Assert.Null(bench.Main.Selection);
            Assert.DoesNotContain(bench.Snapshot.Hosts, item => item.Id == host.Id);
            Assert.All(bench.Dialogs.Asked, request => Assert.True(request.IsDestructive));

            var other = bench.HostNamed("bastion");
            bench.Main.OpenDetails(other.Id);
            await bench.Vaults.RemoveAsync([other.Id], bench.Vault); // From another device.
            await UiThread.Until(() => bench.Main.Panel is null);
        },
        demo: true);

    [Fact]
    public void Removing_the_group_on_screen_goes_back_to_the_top() => Bench.Run(
        async bench =>
        {
            bench.Main.Navigate(bench.GroupNamed("Databases").Id);
            await bench.Main.RemoveAsync(bench.GroupNamed("Production").Id);
            Assert.Null(bench.Main.Location);
            Assert.Equal(10, bench.Snapshot.Hosts.Count());
        },
        demo: true);

    [Theory]
    [InlineData(DialogChoice.Primary, 1, 3)]
    [InlineData(DialogChoice.Secondary, 0, 3)]
    [InlineData(DialogChoice.Cancel, 0, 2)]
    public void Copying_a_host_asks_about_its_key(DialogChoice answer, int keys, int hosts) => Bench.Run(
        async bench =>
        {
            var shared = bench.Main.OtherVaults.Single();
            bench.Dialogs.Answer = answer;
            await bench.Main.TransferAsync(bench.HostNamed("bastion").Id, shared, TransferMode.Copy);
            Assert.Equal("Without key", Assert.Single(bench.Dialogs.Asked).SecondaryAction);
            var target = await bench.Vaults.GetSnapshotAsync(shared.Id);
            Assert.Equal((keys, hosts), (target.Keys.Count(), target.Hosts.Count()));
            Assert.Contains(bench.Snapshot.Hosts, host => host.Label == "bastion");
        },
        demo: true);

    [Fact]
    public void Vaults_of_this_computer_can_be_added_renamed_and_deleted() => Bench.Run(async bench =>
    {
        bench.Dialogs.Text = " Lab ";
        await bench.Main.AddLocalVaultAsync();
        Assert.Equal("Lab", bench.Snapshot.Vault.Name);
        bench.Dialogs.Text = "Workshop";
        await bench.Main.RenameLocalVaultAsync(bench.Snapshot.Vault);
        Assert.Equal("Workshop", bench.Snapshot.Vault.Name);
        await bench.Main.DeleteLocalVaultAsync(bench.Snapshot.Vault);
        Assert.Equal("Personal", Assert.Single(bench.Main.Store.Vaults).Name);
        Assert.Equal("Personal", bench.Snapshot.Vault.Name);
        await bench.Main.DeleteLocalVaultAsync(bench.Snapshot.Vault);
        Assert.Single(bench.Main.Store.Vaults);
    });
}
