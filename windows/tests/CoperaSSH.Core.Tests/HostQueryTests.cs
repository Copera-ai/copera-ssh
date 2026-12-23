using CoperaSSH.Crypto;

namespace CoperaSSH.Core.Tests;

public class HostQueryTests
{
    // Prod › Database, and Staging, at the root; one host at the root and one per group.
    private readonly VaultBuilder _vault = new();
    private readonly HostGroup _prod;
    private readonly HostGroup _database;
    private readonly HostGroup _staging;

    public HostQueryTests()
    {
        _prod = _vault.Group("Prod", created: 1);
        _database = _vault.Group("Database", _prod.Id, created: 2);
        _staging = _vault.Group("Staging", created: 3);
        _vault.Host("Web", "web.example.com", created: 10, tags: "edge");
        _vault.Host("API", "api.example.com", _prod.Id, created: 11, tags: "prod");
        _vault.Host("db-primary", "192.0.2.12", _database.Id, created: 12, tags: ["prod", "db"]);
        _vault.Host("Stage", "198.51.100.20", _staging.Id, created: 13);
    }

    [Fact]
    public void The_root_flattens_hosts_and_lists_top_level_groups()
    {
        _vault.Group("Orphan", ItemId.NewId()); // A dangling parent still shows at the root.
        var listing = List(null);
        Assert.Equal(["Orphan", "Prod", "Staging"], listing.Groups.Select(group => group.Name));
        Assert.Equal(["API", "db-primary", "Stage", "Web"], Labels(listing));
        Assert.Empty(listing.Breadcrumb);
    }

    [Fact]
    public void A_group_shows_its_direct_children_and_breadcrumb()
    {
        var prod = List(_prod.Id);
        Assert.Equal([_database.Id], prod.Groups.Select(group => group.Id));
        Assert.Equal(["API"], Labels(prod));
        Assert.Equal([_prod.Id, _database.Id], List(_database.Id).Breadcrumb.Select(group => group.Id));
    }

    [Theory]
    [InlineData("  DB-PRIM ", "db-primary")]
    [InlineData("198.51.100", "Stage")]
    [InlineData("EXAMPLE.COM", "API,Web")]
    [InlineData("nothing", "")]
    public void Search_matches_label_or_address_and_hides_groups(string search, string expected)
    {
        var listing = List(null, search);
        Assert.Empty(listing.Groups);
        Assert.Equal(expected, string.Join(",", Labels(listing)));
    }

    [Fact]
    public void Search_ignores_accents_and_stays_below_the_location()
    {
        _vault.Host("Café Server", "192.0.2.77");
        Assert.Equal(["Café Server"], Labels(List(null, "cafe server")));
        Assert.Equal(["db-primary"], Labels(List(_prod.Id, "db")));
        Assert.Empty(Labels(List(_staging.Id, "db")));
        Assert.Equal(2, List(null, "   ").Groups.Count);
    }

    [Fact]
    public void The_tag_filter_combines_with_location_and_search()
    {
        Assert.Equal(["API", "db-primary"], Labels(List(null, tag: "prod")));
        Assert.Empty(List(null, tag: "prod").Groups);
        Assert.Equal(["API"], Labels(List(_prod.Id, tag: "prod")));
        Assert.Equal(["API"], Labels(List(null, "api", "prod")));
        Assert.Empty(Labels(List(null, tag: "missing")));
    }

    [Theory]
    [InlineData(ItemSort.NameAscending, "alpha,Bravo,host9,Host10")]
    [InlineData(ItemSort.NameDescending, "Host10,host9,Bravo,alpha")]
    [InlineData(ItemSort.Newest, "alpha,Host10,Bravo,host9")]
    [InlineData(ItemSort.Oldest, "host9,Bravo,Host10,alpha")]
    public void Sorts_ignore_case_and_order_numbers_by_value(ItemSort sort, string expected)
    {
        var vault = new VaultBuilder();
        foreach (var (name, created) in new[] { ("alpha", 4), ("Bravo", 2), ("Host10", 3), ("host9", 1) })
        {
            vault.Host(name, created: created);
            vault.Group(name, created: created);
        }

        var listing = HostQuery.Listing(vault.Snapshot, null, sort: sort);
        Assert.Equal(expected, string.Join(",", Labels(listing)));
        Assert.Equal(expected, string.Join(",", listing.Groups.Select(group => group.Name)));
    }

    [Fact]
    public void Keys_sort_by_creation_and_known_hosts_by_trust_date()
    {
        KeyItem[] keys =
        [
            VaultBuilder.NewKey(_vault.VaultId, "b") with { Metadata = VaultBuilder.Created(1) },
            VaultBuilder.NewKey(_vault.VaultId, "a") with { Metadata = VaultBuilder.Created(2) },
        ];
        Assert.Equal(["b", "a"], HostQuery.Sorted(keys, ItemSort.Oldest).Select(key => key.Label));
        Assert.Equal(["a", "b"], HostQuery.Sorted(keys, ItemSort.NameAscending).Select(key => key.Label));
        KnownHost Trusted(string host, int day) => new()
        {
            VaultId = _vault.VaultId,
            HostPattern = host,
            KeyType = "t",
            PublicKey = "AAAA",
            AddedAt = new DateTimeOffset(2026, 1, day, 0, 0, 0, TimeSpan.Zero),
        };
        Assert.Equal(["y", "x"], HostQuery.Sorted([Trusted("x", 1), Trusted("y", 2)], ItemSort.Newest).Select(host => host.HostPattern));
    }

    [Fact]
    public void Subtitles_show_the_login_then_the_tags()
    {
        var key = _vault.Key("Deploy Key");
        var ops = _vault.Add(_vault.Group("Ops") with { Username = "ops" });
        string Subtitle(Host host) => HostQuery.Subtitle(host, _vault.Snapshot);
        Assert.Equal("ssh", Subtitle(_vault.Host("Bare")));
        Assert.Equal("ssh", Subtitle(_vault.Host("Dangling") with { KeyId = ItemId.NewId() }));
        Assert.Equal("ssh, ops", Subtitle(_vault.Host("Inherited", parent: ops.Id)));
        Assert.Equal("ssh, Deploy Key, prod", Subtitle(_vault.Host("Key", tags: "prod") with { KeyId = key.Id }));
        Assert.Equal("ssh, root, prod, web", Subtitle(_vault.Host("Both", tags: ["prod", "web"]) with { KeyId = key.Id, Username = "root" }));
        Assert.Equal(["0 Hosts", "1 Host", "2 Hosts"], Enumerable.Range(0, 3).Select(HostQuery.HostCountText));
    }

    [Fact]
    public void Palette_search_ranks_name_then_address_then_the_rest()
    {
        var vault = new VaultBuilder();
        vault.Host("Mail", "alpha.example.com");
        vault.Host("Backup alpha", "198.51.100.3");
        vault.Host("Cache", "198.51.100.4", tags: "alps-region");
        vault.Host("Alpine", "192.0.2.5");
        vault.Host("Nothing", "192.0.2.6");
        IEnumerable<string> Search(string query, int limit = 20) =>
            HostQuery.Search(vault.Snapshot.Hosts, query, limit).Select(host => host.DisplayName);
        Assert.Equal(["Alpine", "Mail", "Backup alpha", "Cache"], Search(" ALP "));
        Assert.Equal(["Alpine", "Mail"], Search("alp", 2));
        Assert.Equal(["Alpine", "Backup alpha", "Cache", "Mail", "Nothing"], Search(""));
    }

    private static IEnumerable<string> Labels(HostListing listing) => listing.Hosts.Select(host => host.DisplayName);

    private HostListing List(ItemId? location, string search = "", string? tag = null) =>
        HostQuery.Listing(_vault.Snapshot, location, search, tag, ItemSort.NameAscending);
}
