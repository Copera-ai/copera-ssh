using CoperaSSH.Crypto;

namespace CoperaSSH.Core;

/// <summary>A repository kept in memory only, for tests, previews and the app before sync exists.</summary>
public sealed class InMemoryVaultRepository : IVaultRepository
{
    private readonly Lock _gate = new();
    private readonly Dictionary<ObjectId, VaultSnapshot> _snapshots = [];
    private readonly List<ObjectId> _order = [];

    public InMemoryVaultRepository(params IEnumerable<Vault> vaults)
    {
        ArgumentNullException.ThrowIfNull(vaults);
        foreach (var vault in vaults)
        {
            AddVault(vault);
        }
    }

    public event EventHandler<VaultChangedEventArgs>? Changed;

    public void AddVault(Vault vault)
    {
        ArgumentNullException.ThrowIfNull(vault);
        lock (_gate)
        {
            if (!_snapshots.TryAdd(vault.Id, VaultSnapshot.Empty(vault)))
            {
                return;
            }

            _order.Add(vault.Id);
        }

        Notify(null);
    }

    public Task<IReadOnlyList<Vault>> GetVaultsAsync()
    {
        lock (_gate)
        {
            return Task.FromResult<IReadOnlyList<Vault>>([.. _order.Select(id => _snapshots[id].Vault)]);
        }
    }

    public Task<VaultSnapshot> GetSnapshotAsync(ObjectId vaultId) => Attempt(() =>
    {
        lock (_gate)
        {
            return Snapshot(vaultId);
        }
    });

    public Task SaveAsync(VaultItem item)
    {
        ArgumentNullException.ThrowIfNull(item);
        return Edit(item.VaultId, snapshot =>
        {
            snapshot.Validate(item);
            return snapshot.Put(item);
        });
    }

    public Task RemoveAsync(IReadOnlyList<ItemId> ids, ObjectId vaultId) => Edit(vaultId, snapshot => snapshot.Remove(ids));

    public Task AddTagAsync(string tag, ObjectId vaultId) => Edit(vaultId, snapshot => snapshot.AddTags([tag]));

    public Task RenameTagAsync(string tag, string newName, ObjectId vaultId) => Edit(vaultId, snapshot => snapshot.RenameTag(tag, newName));

    public Task DeleteTagAsync(string tag, ObjectId vaultId) => Edit(vaultId, snapshot => snapshot.DeleteTag(tag));

    public Task<IReadOnlyDictionary<ItemId, ItemId>> TransferAsync(TransferRequest request)
    {
        ArgumentNullException.ThrowIfNull(request);
        return Attempt<IReadOnlyDictionary<ItemId, ItemId>>(() =>
        {
            TransferResult? result;
            lock (_gate)
            {
                result = VaultTransfer.Plan(request, Snapshot(request.Source), Snapshot(request.Destination));
                if (result is null)
                {
                    return new Dictionary<ItemId, ItemId>();
                }

                _snapshots[request.Destination] = result.Target;
                if (result.Source is not null)
                {
                    _snapshots[request.Source] = result.Source;
                }
            }

            Notify(request.Destination);
            if (result.Source is not null)
            {
                Notify(request.Source);
            }

            return result.IdMap;
        });
    }

    private Task<bool> Edit(ObjectId vaultId, Func<VaultSnapshot, VaultSnapshot> edit) => Attempt(() =>
    {
        lock (_gate)
        {
            var before = Snapshot(vaultId);
            var after = edit(before);
            if (ReferenceEquals(before, after))
            {
                return false;
            }

            _snapshots[vaultId] = after;
        }

        Notify(vaultId);
        return true;
    });

    private VaultSnapshot Snapshot(ObjectId vaultId) =>
        _snapshots.GetValueOrDefault(vaultId) ?? throw new VaultRepositoryException(VaultRepositoryError.VaultNotFound);

    private void Notify(ObjectId? vaultId) => Changed?.Invoke(this, new VaultChangedEventArgs(vaultId));

    /// <summary>A refusal arrives through the task, as it will from the real repository.</summary>
    private static Task<T> Attempt<T>(Func<T> work)
    {
        try
        {
            return Task.FromResult(work());
        }
        catch (VaultRepositoryException exception)
        {
            return Task.FromException<T>(exception);
        }
    }
}
