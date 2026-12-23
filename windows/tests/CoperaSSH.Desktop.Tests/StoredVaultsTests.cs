using CoperaSSH.Core;
using CoperaSSH.Sync;

namespace CoperaSSH.Desktop.Tests;

public sealed class StoredVaultsTests
{
    [Fact]
    public async Task Vaults_are_there_the_next_time_and_need_their_key()
    {
        using var folder = new TemporaryFolder();
        using var keys = new InMemoryLocalVaultKeyStore();
        using (var vaults = new StoredLocalVaults(folder.Path, keys))
        {
            var personal = (await vaults.GetVaultsAsync()).Single();
            await vaults.SaveAsync(new Host { VaultId = personal.Id, Address = "a.example.com" });
            await vaults.RenameVaultAsync(personal.Id, "Mine");
        }

        using (var second = new StoredLocalVaults(folder.Path, keys))
        {
            var vault = (await second.GetVaultsAsync()).Single();
            Assert.Equal("Mine", vault.Name);
            Assert.Equal("a.example.com", (await second.GetSnapshotAsync(vault.Id)).Hosts.Single().Address);
        }

        using var none = new InMemoryLocalVaultKeyStore();
        Assert.Equal(LocalVaultError.KeyMissing, Assert.Throws<LocalVaultException>(() => new StoredLocalVaults(folder.Path, none)).Error);
    }
}
