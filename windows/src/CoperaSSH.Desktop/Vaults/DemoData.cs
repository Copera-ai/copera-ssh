using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Desktop;

/// <summary>
/// Invented vaults for <c>--demo</c>. Documentation addresses (RFC 5737) and <c>example.com</c> names; the keys are not keys.
/// </summary>
public static class DemoData
{
    public static async Task PopulateAsync(ILocalVaults vaults)
    {
        ArgumentNullException.ThrowIfNull(vaults);
        var personal = (await vaults.GetVaultsAsync()).First(vault => vault.Kind == VaultKind.Personal).Id;
        var shared = new Vault(ObjectId.NewId(), "Shared Infra", VaultKind.Shared);
        await vaults.AddVaultAsync(shared);
        foreach (var item in Personal(personal).Concat(Shared(shared.Id)))
        {
            await vaults.SaveAsync(item);
        }

        await vaults.AddTagAsync("legacy", personal);
    }

    private static ItemMetadata Ago(int minutes)
    {
        var date = DateTimeOffset.UtcNow.AddMinutes(-minutes);
        return new ItemMetadata(date, date);
    }

    private static IEnumerable<VaultItem> Personal(ObjectId vault)
    {
        var deploy = new KeyItem
        {
            VaultId = vault,
            Label = "deploy-ed25519",
            KeyType = "ssh-ed25519",
            Metadata = Ago(900),
            PublicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDemoOnlyNotARealPublicKeyValue000000000 demo@example.com",
        };
        var legacy = new KeyItem
        {
            VaultId = vault,
            Label = "legacy-rsa",
            KeyType = "ssh-rsa",
            Metadata = Ago(1200),
            PublicKey = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABDemoOnlyNotARealPublicKey demo@example.com",
        };
        var runner = new KeyItem { VaultId = vault, Label = "ci-runner", KeyType = "ecdsa-sha2-nistp256", Metadata = Ago(300) };
        var production = new HostGroup { VaultId = vault, Name = "Production", Username = "ops", KeyId = deploy.Id, Metadata = Ago(800) };
        var databases = new HostGroup { VaultId = vault, Name = "Databases", ParentId = production.Id, Port = 2222, Metadata = Ago(700) };
        var web = new HostGroup { VaultId = vault, Name = "Web", ParentId = production.Id, Metadata = Ago(650) };
        var staging = new HostGroup { VaultId = vault, Name = "Staging", Username = "deploy", Metadata = Ago(600) };
        var lab = new HostGroup { VaultId = vault, Name = "Home Lab", Metadata = Ago(100) };
        return
        [
            deploy, legacy, runner, production, databases, web, staging, lab,
            new Host { VaultId = vault, Address = "192.0.2.21", Label = "api-1", ParentId = web.Id, Tags = ["prod"], Metadata = Ago(500) },
            new Host { VaultId = vault, Address = "192.0.2.22", Label = "api-2", ParentId = web.Id, Tags = ["prod"], Metadata = Ago(490) },
            new Host
            {
                VaultId = vault, Address = "db-primary.example.com", Label = "db-primary", ParentId = databases.Id,
                Tags = ["prod", "postgres"], Metadata = Ago(480),
            },
            new Host
            {
                VaultId = vault, Address = "db-replica.example.com", Label = "db-replica", ParentId = databases.Id,
                Tags = ["postgres"], Metadata = Ago(470),
            },
            new Host { VaultId = vault, Address = "198.51.100.14", Label = "staging-app", ParentId = staging.Id, Metadata = Ago(400) },
            new Host { VaultId = vault, Address = "198.51.100.15", ParentId = staging.Id, Metadata = Ago(390) },
            new Host
            {
                VaultId = vault, Address = "nas.example.com", Label = "nas", Comment = "Storage box in the closet", Username = "admin",
                Password = "demo-password", ParentId = lab.Id, Tags = ["home"], TerminalTheme = "nord", Metadata = Ago(90),
            },
            new Host
            {
                VaultId = vault, Address = "192.0.2.40", Label = "pi-hole", Username = "pi", ParentId = lab.Id, Tags = ["home"],
                Metadata = Ago(80),
            },
            new Host
            {
                VaultId = vault, Address = "bastion.example.com", Label = "bastion", Username = "jump", KeyId = legacy.Id,
                StartupCommand = "tmux attach || tmux", Metadata = Ago(60),
            },
            new Host { VaultId = vault, Address = "192.0.2.77", Label = "build-box", KeyId = runner.Id, Metadata = Ago(30) },
            new KnownHost
            {
                VaultId = vault, HostPattern = "bastion.example.com", KeyType = "ssh-ed25519",
                PublicKey = "AAAAC3NzaC1lZDI1NTE5AAAAIDemoFingerprintOnly0000000000000000000",
            },
            new KnownHost
            {
                VaultId = vault, HostPattern = "198.51.100.14", Port = 2222, KeyType = "ecdsa-sha2-nistp256",
                PublicKey = "AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYDemoFingerprintOnly",
            },
            new KnownHost
            {
                VaultId = vault, HostPattern = "192.0.2.21", KeyType = "ssh-ed25519",
                PublicKey = "AAAAC3NzaC1lZDI1NTE5AAAAIDemoFingerprintTwo000000000000000000",
            },
        ];
    }

    private static IEnumerable<VaultItem> Shared(ObjectId vault)
    {
        var edge = new HostGroup { VaultId = vault, Name = "Edge", Username = "edge" };
        return
        [
            edge,
            new Host { VaultId = vault, Address = "198.51.100.30", Label = "edge-a", ParentId = edge.Id },
            new Host { VaultId = vault, Address = "198.51.100.31", Label = "edge-b", ParentId = edge.Id },
        ];
    }
}
