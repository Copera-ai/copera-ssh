using CoperaSSH.Crypto;

namespace CoperaSSH.Core.Tests;

public class ModelTests
{
    private static readonly ObjectId VaultId = ObjectId.NewId();

    [Theory]
    [InlineData("Web", "Web")]
    [InlineData("  ", "192.0.2.1")]
    [InlineData(null, "192.0.2.1")]
    public void A_host_without_a_label_shows_its_address(string? label, string expected) =>
        Assert.Equal(expected, new Host { VaultId = VaultId, Address = "192.0.2.1", Label = label }.DisplayName);

    [Theory]
    [InlineData("ssh-ed25519", "ED25519")]
    [InlineData("ecdsa-sha2-nistp256", "ECDSA")]
    [InlineData("ssh-rsa", "RSA")]
    [InlineData("rsa-sha2-512", "RSA")]
    [InlineData("sk-ssh-ed25519@openssh.com", "SK-SSH-ED25519@OPENSSH.COM")]
    public void Key_types_have_short_names(string type, string expected) =>
        Assert.Equal(expected, new KeyItem { VaultId = VaultId, Label = "K", KeyType = type }.TypeDisplayName);

    [Fact]
    public void Items_compare_by_value_and_never_print_their_content()
    {
        var host = new Host { VaultId = VaultId, Address = "a.example.com", Password = "hunter2", Tags = ["a", "b"] };
        Assert.Equal(host, host with { Tags = ["a", "b"] });
        Assert.NotEqual(host, host with { Tags = ["b", "a"] });
        Assert.Equal($"Host({host.Id})", host.ToString());
        Assert.DoesNotContain("hunter2", $"{host with { Id = ItemId.NewId() }} {new EffectiveConfig { Password = "hunter2" }}", StringComparison.Ordinal);
    }

    [Fact]
    public void Groups_know_whether_they_set_defaults()
    {
        var group = new HostGroup { VaultId = VaultId, Name = "G", Username = "  " };
        Assert.False(group.HasSshDefaults);
        Assert.True((group with { Port = 2200 }).HasSshDefaults);
        Assert.True((group with { KeyId = ItemId.NewId() }).HasSshDefaults);
    }

    [Fact]
    public void An_unknown_vault_kind_reads_as_shared() =>
        Assert.Equal([VaultKind.Personal, VaultKind.Shared, VaultKind.Shared], new[] { "personal", "shared", "new" }.Select(Vault.ParseKind));

    [Fact]
    public void The_brand_comes_from_brand_json()
    {
        Assert.NotEmpty(AppBrand.Name);
        Assert.Equal("ai.copera.ssh", AppBrand.BundleId);
        Assert.All([AppBrand.Slug, AppBrand.UrlScheme], value => Assert.Matches("^[a-z-]+$", value));
        Assert.Contains(AppBrand.Repository, AppBrand.SupportUrl.AbsoluteUri, StringComparison.Ordinal);
        var product = typeof(AppBrand).Assembly.GetCustomAttributes(typeof(System.Reflection.AssemblyProductAttribute), false);
        Assert.Equal(AppBrand.Name, ((System.Reflection.AssemblyProductAttribute)Assert.Single(product)).Product);
    }
}
