using System.Collections.Concurrent;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Desktop;

/// <summary>What the vaults of this computer offer besides their items: the app manages them itself while signed out.</summary>
public interface ILocalVaults : IVaultRepository
{
    Task AddVaultAsync(Vault vault);

    Task RenameVaultAsync(ObjectId vaultId, string name);

    Task DeleteVaultAsync(ObjectId vaultId);

    /// <summary>Another value after every change of an item, also after a restart. It tells nothing about what is in it.</summary>
    Task<IReadOnlyDictionary<ItemId, string>> GetItemVersionsAsync(ObjectId vaultId);

    /// <summary>Deletes everything. Open them again to go on.</summary>
    Task WipeAsync();
}

/// <summary>Local vaults that last until the app closes: tests and <c>--demo</c>.</summary>
public sealed class MemoryLocalVaults : ILocalVaults
{
    private readonly InMemoryVaultRepository _items;
    private readonly ConcurrentDictionary<ObjectId, string> _names = [];
    private readonly ConcurrentDictionary<ObjectId, bool> _deleted = [];
    private readonly ConcurrentDictionary<ItemId, (JsonObject Content, string Version)> _versions = [];

    public MemoryLocalVaults(params IEnumerable<Vault> vaults)
    {
        _items = new InMemoryVaultRepository(vaults);
        _items.Changed += (_, change) => Changed?.Invoke(this, change);
    }

    public event EventHandler<VaultChangedEventArgs>? Changed;

    public static MemoryLocalVaults WithPersonal() => new(new Vault(ObjectId.NewId(), "Personal", VaultKind.Personal));

    public async Task<IReadOnlyList<Vault>> GetVaultsAsync() =>
        [.. (await _items.GetVaultsAsync()).Where(vault => !_deleted.ContainsKey(vault.Id)).Select(Named)];

    public async Task<VaultSnapshot> GetSnapshotAsync(ObjectId vaultId)
    {
        if (_deleted.ContainsKey(vaultId))
        {
            throw new VaultRepositoryException(VaultRepositoryError.VaultNotFound);
        }

        var snapshot = await _items.GetSnapshotAsync(vaultId);
        return snapshot with { Vault = Named(snapshot.Vault) };
    }

    public Task AddVaultAsync(Vault vault)
    {
        _items.AddVault(vault);
        return Task.CompletedTask;
    }

    public Task RenameVaultAsync(ObjectId vaultId, string name)
    {
        _names[vaultId] = name;
        Changed?.Invoke(this, new VaultChangedEventArgs(null));
        return Task.CompletedTask;
    }

    public Task DeleteVaultAsync(ObjectId vaultId)
    {
        _deleted[vaultId] = true;
        Changed?.Invoke(this, new VaultChangedEventArgs(null));
        return Task.CompletedTask;
    }

    public async Task<IReadOnlyDictionary<ItemId, string>> GetItemVersionsAsync(ObjectId vaultId) =>
        (await GetSnapshotAsync(vaultId)).Items.Values.ToDictionary(item => item.Id, item =>
        {
            var content = ItemDocument.Encode(item);
            return _versions.AddOrUpdate(
                item.Id, _ => (content, Guid.NewGuid().ToString()),
                (_, known) => known.Content.Equals(content) ? known : (content, Guid.NewGuid().ToString())).Version;
        });

    /// <summary>These can be used right after: an empty personal vault is there.</summary>
    public async Task WipeAsync()
    {
        foreach (var vault in await GetVaultsAsync())
        {
            _deleted[vault.Id] = true;
        }

        await AddVaultAsync(new Vault(ObjectId.NewId(), "Personal", VaultKind.Personal));
    }

    public Task SaveAsync(VaultItem item) => _items.SaveAsync(item);

    public Task RemoveAsync(IReadOnlyList<ItemId> ids, ObjectId vaultId) => _items.RemoveAsync(ids, vaultId);

    public Task<IReadOnlyDictionary<ItemId, ItemId>> TransferAsync(TransferRequest request) => _items.TransferAsync(request);

    public Task AddTagAsync(string tag, ObjectId vaultId) => _items.AddTagAsync(tag, vaultId);

    public Task RenameTagAsync(string tag, string newName, ObjectId vaultId) => _items.RenameTagAsync(tag, newName, vaultId);

    public Task DeleteTagAsync(string tag, ObjectId vaultId) => _items.DeleteTagAsync(tag, vaultId);

    private Vault Named(Vault vault) => _names.TryGetValue(vault.Id, out var name) ? vault with { Name = name } : vault;
}
