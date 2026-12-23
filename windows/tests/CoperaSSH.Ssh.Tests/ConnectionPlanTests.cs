using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Keys;

namespace CoperaSSH.Ssh.Tests;

public class ConnectionPlanTests
{
    private static readonly ObjectId VaultId = ObjectId.Parse("0123456789abcdef01234567");

    [Fact]
    public void A_host_takes_what_it_lacks_from_its_groups()
    {
        using var generated = SshPrivateKey.Generate(SshKeyGenerationType.Ed25519);
        var key = new KeyItem { VaultId = VaultId, Label = "Key", KeyType = "ssh-ed25519", PrivateKey = generated.ToOpenSshText() };
        var group = new HostGroup { VaultId = VaultId, Name = "Group", Username = "root", Port = 2200, KeyId = key.Id };
        var host = new Host
        {
            VaultId = VaultId,
            Label = "Host",
            Address = " server.example ",
            ParentId = group.Id,
            Password = "secret-value",
            StartupCommand = "uptime",
            Extras = JsonObject.Empty.With(ConnectionPlan.LegacyAlgorithmsField, JsonValue.From(true)),
        };

        var plan = ConnectionPlan.ForHost(host, Snapshot(key, group, host));
        var request = plan.CreateRequest(new FakePrompts());

        Assert.Equal(("server.example", 2200, "root"), (request.Host, request.Port, request.Username));
        Assert.Equal(("secret-value", "uptime", true), (request.Password, request.StartupCommand, request.LegacyAlgorithms));
        Assert.Equal(("Key", false), (request.Identity!.Label, request.Identity.IsEncrypted));
        Assert.Equal(VaultId, plan.VaultId);
        Assert.DoesNotContain("secret-value", $"{plan} {request}", StringComparison.Ordinal);
    }

    [Fact]
    public void Quick_connect_without_a_name_asks_for_one()
    {
        var plan = ConnectionPlan.ForQuickConnect(QuickConnectTarget.Parse("server.example:2222")!);

        var exception = Assert.Throws<ConnectionPlanException>(() => plan.CreateRequest(new FakePrompts()));

        Assert.Equal(ConnectionProblem.MissingUsername, exception.Problem);
        Assert.Equal("[server.example]:2222", plan.Endpoint);
        Assert.Null(plan.VaultId);
        Assert.Equal("me", (plan with { Username = "me" }).CreateRequest(new FakePrompts()).Username);
    }

    [Fact]
    public void A_key_that_cannot_be_read_is_named()
    {
        var plan = new ConnectionPlan
        {
            Address = "server.example",
            Username = "me",
            Key = new KeyItem { VaultId = VaultId, Label = "Old key", KeyType = "ssh-rsa", PrivateKey = "nonsense" },
        };

        var exception = Assert.Throws<ConnectionPlanException>(() => plan.CreateRequest(new FakePrompts()));

        Assert.Equal(ConnectionProblem.UnreadableKey, exception.Problem);
        Assert.Contains("Old key", exception.Message, StringComparison.Ordinal);
        Assert.DoesNotContain("nonsense", exception.Message, StringComparison.Ordinal);
    }

    private static VaultSnapshot Snapshot(params VaultItem[] items) =>
        VaultSnapshot.Create(new Vault(VaultId, "Vault", VaultKind.Personal), items, []);
}
