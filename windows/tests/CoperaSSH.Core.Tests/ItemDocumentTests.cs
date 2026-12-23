using System.Text;
using CoperaSSH.Crypto;

namespace CoperaSSH.Core.Tests;

public class ItemDocumentTests
{
    private static readonly ItemId Id = ItemId.NewId();
    private static readonly ObjectId VaultId = ObjectId.NewId();

    public static TheoryData<VaultItem> EveryKind =>
    [
        new Host
        {
            VaultId = VaultId,
            Address = "web-01.example.com",
            Label = "Web One",
            Comment = "fixture",
            Port = 2222,
            Username = "deploy",
            Password = " fixture-secret ",
            KeyId = ItemId.NewId(),
            StartupCommand = "uptime",
            ParentId = ItemId.NewId(),
            Tags = ["prod", "web"],
            TerminalTheme = "nord",
        },
        new HostGroup
        {
            VaultId = VaultId,
            Name = "Prod",
            ParentId = ItemId.NewId(),
            Port = 2200,
            Username = "ops",
            Password = "fixture-pw",
            KeyId = ItemId.NewId(),
        },
        VaultBuilder.NewKey(VaultId) with { Passphrase = "fixture-passphrase" },
        new KnownHost
        {
            VaultId = VaultId,
            HostPattern = "web-01.example.com",
            Port = 2222,
            KeyType = "ssh-ed25519",
            PublicKey = "AAAAfixture",
            AddedAt = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000),
        },
    ];

    [Theory]
    [MemberData(nameof(EveryKind), DisableDiscoveryEnumeration = true)]
    public void Every_kind_round_trips_through_json(VaultItem item)
    {
        var document = (JsonObject)JsonValue.Parse(ItemDocument.Encode(item).Encode());
        Assert.Equal(item, ItemDocument.Decode(document, item.Id, item.VaultId) with { Metadata = item.Metadata });
    }

    [Fact]
    public void Unset_fields_are_not_written() => Assert.Equal(
        """{"kind":"host","address":"192.0.2.12"}""",
        Text(new Host { VaultId = VaultId, Address = "192.0.2.12", Label = "  ", Username = "", Password = "" }));

    [Fact]
    public void Known_hosts_write_and_default_their_date_and_port()
    {
        var knownHost = Decode<KnownHost>("""{"kind":"knownHost","hostPattern":"198.51.100.7","keyType":"t","publicKey":"AAAA"}""");
        Assert.Equal((22, DateTimeOffset.UnixEpoch, "198.51.100.7"), (knownHost.Port, knownHost.AddedAt, knownHost.DisplayName));
        Assert.Equal("[198.51.100.7]:2222", (knownHost with { Port = 2222 }).DisplayName);
        Assert.Contains(
            "\"addedAt\":\"2027-01-15T08:00:00Z\"", Text(knownHost with { AddedAt = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000) }),
            StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("2026-12-13T10:00:00Z", 0)]
    [InlineData("2026-12-13T10:00:00.123Z", 123)]
    [InlineData("2026-12-13T07:00:00-03:00", 0)]
    public void Dates_parse_with_and_without_a_fraction(string text, int milliseconds)
    {
        var json = $$"""{"kind":"knownHost","hostPattern":"a","keyType":"t","publicKey":"AAAA","addedAt":"{{text}}"}""";
        Assert.Equal(new DateTimeOffset(2026, 12, 13, 10, 0, 0, milliseconds, TimeSpan.Zero), Decode<KnownHost>(json).AddedAt);
    }

    [Fact]
    public void Unknown_fields_survive_an_edit_exactly_as_written()
    {
        var host = Decode<Host>(
            """{"future":1.50,"kind":"host","address":"a.example.com","big":123456789012345678901,"env":[{"name":"LANG"}],"none":null}""");
        Assert.Equal(["future", "big", "env", "none"], host.Extras.Members.Select(member => member.Key));
        Assert.Equal(
            """{"kind":"host","address":"a.example.com","label":"Edited","future":1.50,"big":123456789012345678901,"env":[{"name":"LANG"}],"none":null}""",
            Text(host with { Label = "Edited" }));
    }

    [Fact]
    public void A_null_field_reads_as_absent()
    {
        var host = Decode<Host>("""{"kind":"host","address":"a","label":null,"port":null,"keyId":null,"parentId":null,"tags":null}""");
        Assert.Empty(host.Extras.Members);
        Assert.Equal("""{"kind":"host","address":"a"}""", Text(host));
    }

    [Fact]
    public void A_known_field_of_the_wrong_shape_survives_until_it_is_set()
    {
        const string Json = """{"kind":"host","address":"a","keyId":"legacy-key-ref","port":70000,"tags":["ok",1],"username":true}""";
        var host = Decode<Host>(Json);
        Assert.Equal((null, null, 0, null), (host.KeyId, host.Port, host.Tags.Count, host.Username));
        Assert.Equal(Json, Text(host));
        Assert.Equal(
            $$"""{"kind":"host","address":"a","port":2200,"keyId":"{{Id}}","tags":["fixed"],"username":true}""",
            Text(host with { Port = 2200, KeyId = Id, Tags = ["fixed"] }));
    }

    [Theory]
    [InlineData("""{"kind":"snippet","script":"echo fixture","nested":{"a":[null]}}""")]
    [InlineData("""{"kind":"tagList","tags":["prod"]}""")]
    [InlineData("""{"address":"web-01.example.com"}""")]
    [InlineData("""{"kind":"host","label":"No address"}""")]
    [InlineData("""{"kind":"host","address":10}""")]
    [InlineData("""{"kind":"group"}""")]
    [InlineData("""{"kind":"key","label":"Deploy Key"}""")]
    [InlineData("""{"kind":"knownHost","hostPattern":"a","keyType":"t"}""")]
    public void An_item_that_cannot_be_modelled_is_kept_verbatim(string json)
    {
        var item = Decode<UnknownItem>(json);
        Assert.Equal((Id, VaultId), (item.Id, item.VaultId));
        Assert.Equal(json, Text(item));
    }

    private static T Decode<T>(string json)
        where T : VaultItem =>
        Assert.IsType<T>(ItemDocument.Decode((JsonObject)JsonValue.Parse(Encoding.UTF8.GetBytes(json)), Id, VaultId));

    private static string Text(VaultItem item) => Encoding.UTF8.GetString(ItemDocument.Encode(item).Encode());
}
