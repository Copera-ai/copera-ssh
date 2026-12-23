using CoperaSSH.Crypto;

namespace CoperaSSH.Core.Tests;

public class ConfigResolverTests
{
    private readonly VaultBuilder _vault = new();

    [Fact]
    public void Nothing_set_gives_the_defaults()
    {
        var config = _vault.Resolve(_vault.Host("Web"));
        Assert.Equal(new EffectiveConfig { PortSource = new ConfigSource(ConfigSourceKind.Default) }, config);
        Assert.Equal(22, config.Port);
    }

    [Fact]
    public void The_host_wins_over_its_group()
    {
        var hostKey = _vault.Key("Host Key");
        var group = _vault.Add(_vault.Group("Prod") with { Port = 2200, Username = "ops", Password = "group-pw", KeyId = _vault.Key("Group Key").Id });
        var host = _vault.Host("Web", parent: group.Id) with { Port = 2222, Username = "deploy", Password = "host-pw", KeyId = hostKey.Id };
        var source = new ConfigSource(ConfigSourceKind.Host);
        Assert.Equal(
            new EffectiveConfig
            {
                Port = 2222,
                Username = "deploy",
                Password = "host-pw",
                KeyId = hostKey.Id,
                PortSource = source,
                UsernameSource = source,
                PasswordSource = source,
                KeySource = source,
            },
            _vault.Resolve(host));
    }

    [Fact]
    public void Each_field_comes_from_the_nearest_group_that_sets_it()
    {
        var key = _vault.Key("Deploy Key");
        var top = _vault.Add(_vault.Group("Top") with { KeyId = key.Id, Port = 2200, Username = "top-user" });
        var middle = _vault.Add(_vault.Group("Middle", top.Id) with { Password = " middle pw " });
        var bottom = _vault.Add(_vault.Group("Bottom", middle.Id) with { Username = "bottom-user", Port = 2300 });
        // Blank values on the host are inherited.
        var config = _vault.Resolve(_vault.Host("Web", parent: bottom.Id) with { Username = "   ", Password = "" });
        Assert.Equal((2300, "bottom-user", " middle pw ", (ItemId?)key.Id), (config.Port, config.Username, config.Password, config.KeyId));
        Assert.Equal(
            [bottom.Id, bottom.Id, middle.Id, top.Id],
            new[] { config.PortSource, config.UsernameSource, config.PasswordSource, config.KeySource }.Select(source => source.GroupId!.Value));
    }

    [Fact]
    public void A_cycle_ends_the_walk()
    {
        var a = _vault.Group("A");
        var b = _vault.Add(_vault.Group("B", a.Id) with { Port = 2200 });
        a = _vault.Add(a with { ParentId = b.Id, Username = "from-a" });
        var config = _vault.Resolve(_vault.Host("Web", parent: a.Id));
        Assert.Equal(("from-a", 2200), (config.Username, config.Port));
        Assert.Equal([a.Id, b.Id], ConfigResolver.Ancestors(a.Id, _vault.Snapshot).Select(group => group.Id));
    }

    [Fact]
    public void A_key_that_is_missing_or_of_another_vault_is_skipped()
    {
        var foreign = _vault.Add(VaultBuilder.NewKey(ObjectId.NewId(), "Foreign Key"));
        var local = _vault.Key("Local Key");
        var outer = _vault.Add(_vault.Group("Outer") with { KeyId = local.Id });
        var inner = _vault.Add(_vault.Group("Inner", outer.Id) with { KeyId = foreign.Id });
        Assert.Equal(local.Id, _vault.Resolve(_vault.Host("Web", parent: inner.Id) with { KeyId = ItemId.NewId() }).KeyId);
        var alone = _vault.Resolve(_vault.Host("Web") with { KeyId = foreign.Id });
        Assert.Null(alone.KeyId);
        Assert.Equal(ConfigSourceKind.Unset, alone.KeySource.Kind);
    }

    [Fact]
    public void The_walk_stops_at_a_missing_group_or_one_of_another_vault()
    {
        var foreign = _vault.Add(new HostGroup { VaultId = ObjectId.NewId(), Name = "Foreign" });
        foreach (var parent in new ItemId?[] { foreign.Id, ItemId.NewId(), null })
        {
            var child = _vault.Group("Child", parent);
            Assert.Equal([child.Id], ConfigResolver.Ancestors(child.Id, _vault.Snapshot).Select(group => group.Id));
        }

        Assert.Empty(ConfigResolver.Ancestors(null, _vault.Snapshot));
    }
}
