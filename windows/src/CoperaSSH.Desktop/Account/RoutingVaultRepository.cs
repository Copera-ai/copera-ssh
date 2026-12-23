using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Desktop;

/// <summary>
/// The repository everything on screen talks to. It passes each call to one backend at a time: the vaults of this PC, or
/// those of the account. A change of backend tells the listeners to read everything again.
/// </summary>
public sealed class RoutingVaultRepository : IVaultRepository
{
    private volatile IVaultRepository _current;

    public RoutingVaultRepository(IVaultRepository initial)
    {
        ArgumentNullException.ThrowIfNull(initial);
        _current = initial;
        initial.Changed += OnChanged;
    }

    public event EventHandler<VaultChangedEventArgs>? Changed;

    public void Use(IVaultRepository backend)
    {
        ArgumentNullException.ThrowIfNull(backend);
        _current.Changed -= OnChanged;
        _current = backend;
        backend.Changed += OnChanged;
        Changed?.Invoke(this, new VaultChangedEventArgs(null));
    }

    public Task<IReadOnlyList<Vault>> GetVaultsAsync() => _current.GetVaultsAsync();

    public Task<VaultSnapshot> GetSnapshotAsync(ObjectId vaultId) => _current.GetSnapshotAsync(vaultId);

    public Task SaveAsync(VaultItem item) => _current.SaveAsync(item);

    public Task RemoveAsync(IReadOnlyList<ItemId> ids, ObjectId vaultId) => _current.RemoveAsync(ids, vaultId);

    public Task<IReadOnlyDictionary<ItemId, ItemId>> TransferAsync(TransferRequest request) => _current.TransferAsync(request);

    public Task AddTagAsync(string tag, ObjectId vaultId) => _current.AddTagAsync(tag, vaultId);

    public Task RenameTagAsync(string tag, string newName, ObjectId vaultId) => _current.RenameTagAsync(tag, newName, vaultId);

    public Task DeleteTagAsync(string tag, ObjectId vaultId) => _current.DeleteTagAsync(tag, vaultId);

    private void OnChanged(object? sender, VaultChangedEventArgs change)
    {
        if (sender == _current)
        {
            Changed?.Invoke(this, change);
        }
    }
}
