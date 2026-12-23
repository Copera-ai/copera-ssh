using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>"Use without an account": vaults on this PC only, sealed with a key of this PC.</summary>
public class LocalVaultTests
{
    private const string Marker = "LOCAL-MARKER-5512";

    private readonly Vault _work = new(ObjectId.NewId(), "WORK-MARKER", VaultKind.Shared);

    [Fact]
    public async Task Everything_is_there_after_a_restart_and_the_file_is_sealed()
    {
        using var directory = new TempDirectory();
        using var keys = new InMemoryLocalVaultKeyStore();
        Vault personal;
        KeyItem key;
        Host host;
        using (var first = new LocalVaultRepository(directory.Path, keys))
        {
            personal = Assert.Single(await first.GetVaultsAsync());
            Assert.Equal(VaultKind.Personal, personal.Kind);
            key = new KeyItem { VaultId = personal.Id, Label = "deploy", KeyType = "ssh-ed25519", PrivateKey = Marker };
            host = Harness.NewHost(personal) with { Password = Marker, KeyId = key.Id, Tags = ["prod"] };
            await first.SaveAsync(key);
            await first.SaveAsync(host);
            await first.AddTagAsync("unused", personal.Id);
            await first.AddVaultAsync(_work);
        }

        var file = await File.ReadAllBytesAsync(Path.Combine(directory.Path, SyncCache.LocalFileName));
        Assert.False(SyncTests.Contains(file, "MARKER"));
        using (var second = new LocalVaultRepository(directory.Path, keys))
        {
            Assert.Equal([personal, _work], await second.GetVaultsAsync());
            var snapshot = await second.GetSnapshotAsync(personal.Id);
            Assert.Equal(Marker, snapshot.Find<Host>(host.Id)!.Password);
            Assert.Equal(Marker, snapshot.Find<KeyItem>(key.Id)!.PrivateKey);
            Assert.Equal(["prod", "unused"], snapshot.Tags.Order());
            await second.RemoveAsync([host.Id], personal.Id);
            await second.RenameVaultAsync(_work.Id, "Renamed");
        }

        using var third = new LocalVaultRepository(directory.Path, keys);
        Assert.Empty((await third.GetSnapshotAsync(personal.Id)).Hosts);
        Assert.Equal("Renamed", (await third.GetVaultsAsync())[1].Name);
    }

    [Fact]
    public async Task A_missing_or_wrong_key_is_an_error_that_deletes_nothing()
    {
        using var directory = new TempDirectory();
        using var keys = new InMemoryLocalVaultKeyStore();
        using (var repository = new LocalVaultRepository(directory.Path, keys))
        {
            await repository.AddVaultAsync(_work);
        }

        using var none = new InMemoryLocalVaultKeyStore();
        Assert.Equal(LocalVaultError.KeyMissing, Assert.Throws<LocalVaultException>(() => new LocalVaultRepository(directory.Path, none)).Error);
        using var wrong = new InMemoryLocalVaultKeyStore();
        using (var random = SecretBytes.Random(32))
        {
            wrong.SaveKey(random);
        }

        Assert.Equal(LocalVaultError.KeyMismatch, Assert.Throws<LocalVaultException>(() => new LocalVaultRepository(directory.Path, wrong)).Error);
        using (var reopened = new LocalVaultRepository(directory.Path, keys))
        {
            Assert.Contains(_work, await reopened.GetVaultsAsync());
        }

        LocalVaultRepository.DeleteStore(directory.Path, keys);
        Assert.Null(keys.LoadKey());
        using var fresh = new LocalVaultRepository(directory.Path, keys);
        Assert.DoesNotContain(_work, await fresh.GetVaultsAsync());
    }

    [Fact]
    public async Task Wiping_deletes_the_file_and_the_key()
    {
        using var directory = new TempDirectory();
        using var keys = new InMemoryLocalVaultKeyStore();
        using var repository = new LocalVaultRepository(directory.Path, keys);
        await repository.AddVaultAsync(_work);
        await repository.WipeAsync();
        Assert.Null(keys.LoadKey());
        Assert.Empty(Directory.GetFiles(directory.Path));
    }

    [Fact]
    public async Task Items_move_between_local_vaults()
    {
        using var keys = new InMemoryLocalVaultKeyStore();
        using var repository = new LocalVaultRepository(directory: null, keys);
        var personal = Assert.Single(await repository.GetVaultsAsync());
        await repository.AddVaultAsync(_work);
        var host = Harness.NewHost(personal);
        await repository.SaveAsync(host);
        var ids = await repository.TransferAsync(new TransferRequest([host.Id], personal.Id, _work.Id, TransferMode.Move));
        Assert.NotNull((await repository.GetSnapshotAsync(_work.Id)).Find<Host>(ids[host.Id]));
        Assert.Empty((await repository.GetSnapshotAsync(personal.Id)).Hosts);
        await repository.DeleteVaultAsync(_work.Id);
        Assert.Single(await repository.GetVaultsAsync());
    }
}
