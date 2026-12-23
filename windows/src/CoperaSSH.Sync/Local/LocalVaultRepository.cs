using System.Security.Cryptography;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

/// <summary>
/// "Use without an account": vaults that stay on this PC, with no network. Items are sealed as docs/E2E.md §8 says, with a
/// random local key in the place of the vault key, and so is the list of vaults: nothing on disk is plaintext.
/// </summary>
/// <remarks>Not sealed, so the app can add its own interface to it.</remarks>
public class LocalVaultRepository : ILocalVaultRepository
{
    // Protocol constants: where the sealed list lives and what it is sealed as. All-zero ids belong to no real vault or item.
    private const string ListMetaKey = "localVaults";
    private const string ListKind = "localVaultList";
    private const long KeyVersion = 1;

    private static readonly ObjectId ListVaultId = ObjectId.FromBytes(new byte[ObjectId.ByteCount]);
    private static readonly ItemId ListItemId = ItemId.FromBytes(new byte[ItemId.ByteCount]);

    private readonly Lock _gate = new();
    private readonly string? _directory;
    private readonly ILocalVaultKeyStore _keyStore;
    private readonly SyncCache _cache;
    private readonly VaultKey _key;
    private readonly List<VaultSnapshot> _snapshots = [];

    /// <summary>Opens the vaults of this PC, or creates one named "Personal". Reads the disk: keep it off the UI thread.</summary>
    /// <param name="directory">Where the file is; <c>null</c> keeps the vaults in memory.</param>
    /// <param name="keyStore">Where their key is.</param>
    /// <exception cref="LocalVaultException">They exist and do not open. They are left as they are.</exception>
    public LocalVaultRepository(string? directory, ILocalVaultKeyStore keyStore)
    {
        ArgumentNullException.ThrowIfNull(keyStore);
        _directory = directory;
        _keyStore = keyStore;
        try
        {
            _cache = new SyncCache(directory, SyncCache.LocalFileName);
        }
        catch (SyncException exception)
        {
            throw new LocalVaultException(LocalVaultError.Unreadable, exception);
        }

        try
        {
            var list = _cache.GetMeta(ListMetaKey);
            _key = OpenKey(keyStore, exists: list is not null);
            if (list is not null)
            {
                _snapshots.AddRange(OpenList(list).Select(LoadItems));
            }
            else
            {
                _snapshots.Add(VaultSnapshot.Empty(new Vault(ObjectId.NewId(), "Personal", VaultKind.Personal)));
                SaveList(_snapshots);
            }
        }
        catch
        {
            _key?.Dispose();
            _cache.Dispose();
            throw;
        }
    }

    public event EventHandler<VaultChangedEventArgs>? Changed;

    /// <summary>
    /// "Start over": deletes the vaults of this PC and their key without opening them. Only when the user asks for it.
    /// </summary>
    public static void DeleteStore(string directory, ILocalVaultKeyStore keyStore)
    {
        ArgumentNullException.ThrowIfNull(keyStore);
        SyncCache.DeleteFiles(directory, SyncCache.LocalFileName);
        keyStore.DeleteKey();
    }

    public Task<IReadOnlyList<Vault>> GetVaultsAsync() => Run<IReadOnlyList<Vault>>(() => [.. _snapshots.Select(snapshot => snapshot.Vault)]);

    public Task<VaultSnapshot> GetSnapshotAsync(ObjectId vaultId) => Run(() => _snapshots[IndexOf(vaultId)]);

    public Task<IReadOnlyDictionary<ItemId, string>> GetItemVersionsAsync(ObjectId vaultId) => Run<IReadOnlyDictionary<ItemId, string>>(() =>
        _cache.GetItems(vaultId).Where(item => !item.IsDeleted)
            .ToDictionary(item => item.Id, item => Convert.ToBase64String(SHA256.HashData(item.Blob!))));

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

    public async Task<IReadOnlyDictionary<ItemId, ItemId>> TransferAsync(TransferRequest request)
    {
        ArgumentNullException.ThrowIfNull(request);
        var result = await Run(() =>
        {
            var plan = VaultTransfer.Plan(request, _snapshots[IndexOf(request.Source)], _snapshots[IndexOf(request.Destination)]);
            if (plan is not null)
            {
                Commit(plan.Source is null ? [plan.Target] : [plan.Target, plan.Source]);
            }

            return plan;
        });
        if (result is null)
        {
            return new Dictionary<ItemId, ItemId>();
        }

        Notify(request.Destination);
        if (result.Source is not null)
        {
            Notify(request.Source);
        }

        return result.IdMap;
    }

    /// <summary>Does nothing when there is one with this id.</summary>
    public Task AddVaultAsync(Vault vault)
    {
        ArgumentNullException.ThrowIfNull(vault);
        return EditList(snapshots =>
        {
            if (!snapshots.Exists(snapshot => snapshot.Vault.Id == vault.Id))
            {
                snapshots.Add(VaultSnapshot.Empty(vault));
            }
        });
    }

    public Task RenameVaultAsync(ObjectId vaultId, string name) => EditList(snapshots =>
    {
        var index = IndexOf(vaultId);
        snapshots[index] = snapshots[index] with { Vault = snapshots[index].Vault with { Name = name } };
    });

    /// <summary>With its items.</summary>
    public Task DeleteVaultAsync(ObjectId vaultId) => EditList(snapshots =>
    {
        snapshots.RemoveAt(IndexOf(vaultId));
        _cache.DeleteItems(vaultId);
    });

    /// <summary>
    /// After "Sign in to sync" copied everything into the account: deletes the file and the key. The repository is unusable
    /// afterwards.
    /// </summary>
    public async Task WipeAsync()
    {
        await Run(() =>
        {
            _snapshots.Clear();
            _cache.Wipe();
            Dispose();
            if (_directory is not null)
            {
                SyncCache.DeleteFiles(_directory, SyncCache.LocalFileName);
            }

            _keyStore.DeleteKey();
            return true;
        });
        Notify(null);
    }

    public void Dispose()
    {
        Dispose(disposing: true);
        GC.SuppressFinalize(this);
    }

    protected virtual void Dispose(bool disposing)
    {
        if (disposing)
        {
            lock (_gate)
            {
                _cache.Dispose();
                _key.Dispose();
            }
        }
    }

    private static VaultKey OpenKey(ILocalVaultKeyStore keyStore, bool exists)
    {
        using var stored = keyStore.LoadKey();
        if (stored is not null)
        {
            return stored.Length == Protocol.KeySize ? new VaultKey(stored.Span, KeyVersion) : throw new LocalVaultException(LocalVaultError.KeyMismatch);
        }

        if (exists)
        {
            throw new LocalVaultException(LocalVaultError.KeyMissing);
        }

        using var bytes = SecretBytes.Random(Protocol.KeySize);
        keyStore.SaveKey(bytes);
        return new VaultKey(bytes.Span, KeyVersion);
    }

    private Task<T> Run<T>(Func<T> work) => Task.Run(() =>
    {
        lock (_gate)
        {
            return work();
        }
    });

    private async Task Edit(ObjectId vaultId, Func<VaultSnapshot, VaultSnapshot> edit)
    {
        var changed = await Run(() =>
        {
            var before = _snapshots[IndexOf(vaultId)];
            var after = edit(before);
            if (ReferenceEquals(before, after))
            {
                return false;
            }

            Commit([after]);
            return true;
        });
        if (changed)
        {
            Notify(vaultId);
        }
    }

    private async Task EditList(Action<List<VaultSnapshot>> edit)
    {
        await Run(() =>
        {
            List<VaultSnapshot> snapshots = [.. _snapshots];
            _cache.InTransaction(() =>
            {
                edit(snapshots);
                SaveList(snapshots);
            });
            _snapshots.Clear();
            _snapshots.AddRange(snapshots);
            return true;
        });
        Notify(null);
    }

    private int IndexOf(ObjectId vaultId)
    {
        var index = _snapshots.FindIndex(snapshot => snapshot.Vault.Id == vaultId);
        return index >= 0 ? index : throw new VaultRepositoryException(VaultRepositoryError.VaultNotFound);
    }

    /// <summary>Stores what changed, in one transaction, and only then shows it.</summary>
    private void Commit(IReadOnlyList<VaultSnapshot> snapshots)
    {
        List<VaultSnapshot> stored = [];
        _cache.InTransaction(() =>
        {
            foreach (var snapshot in snapshots)
            {
                var vaultId = snapshot.Vault.Id;
                var (updated, writes) = VaultEdits.Changes(_snapshots[IndexOf(vaultId)], snapshot);
                foreach (var write in writes)
                {
                    if (write.Document is null)
                    {
                        _cache.DeleteItem(vaultId, write.Id);
                    }
                    else
                    {
                        _cache.SaveItem(vaultId, new ItemRecord(write.Id, 0, 0, KeyVersion, ItemCodec.Seal(write.Document, write.Id, vaultId, _key)));
                    }
                }

                stored.Add(updated);
            }
        });
        foreach (var snapshot in stored)
        {
            _snapshots[IndexOf(snapshot.Vault.Id)] = snapshot;
        }
    }

    private VaultSnapshot LoadItems(Vault vault)
    {
        try
        {
            var documents = _cache.GetItems(vault.Id).Where(item => !item.IsDeleted)
                .Select(item => KeyValuePair.Create(item.Id, ItemCodec.Open(item.Blob!, item.Id, vault.Id, _key, item.KeyVersion))).ToList();
            return VaultEdits.Build(vault, documents, VaultSnapshot.Empty(vault));
        }
        catch (VaultCryptoException exception)
        {
            throw new LocalVaultException(LocalVaultError.KeyMismatch, exception);
        }
    }

    private void SaveList(IEnumerable<VaultSnapshot> snapshots)
    {
        var vaults = snapshots.Select(snapshot => JsonObject.Empty
            .With("id", JsonValue.From(snapshot.Vault.Id.ToString()))
            .With("name", JsonValue.From(snapshot.Vault.Name))
            .With("kind", JsonValue.From(snapshot.Vault.Kind == VaultKind.Personal ? "personal" : "shared")));
        var document = JsonObject.Empty.With("kind", JsonValue.From(ListKind)).With("vaults", new JsonArray(vaults));
        _cache.SetMeta(ListMetaKey, ItemCodec.Seal(document, ListItemId, ListVaultId, _key));
    }

    private List<Vault> OpenList(byte[] blob)
    {
        JsonObject document;
        try
        {
            document = ItemCodec.Open(blob, ListItemId, ListVaultId, _key, KeyVersion);
        }
        catch (VaultCryptoException exception)
        {
            throw new LocalVaultException(LocalVaultError.KeyMismatch, exception);
        }

        return document["vaults"] is JsonArray vaults ? [.. vaults.Values.Select(ReadVault)] : throw new LocalVaultException(LocalVaultError.Unreadable);
    }

    private static Vault ReadVault(JsonValue value) =>
        value is JsonObject vault && ObjectId.TryParse(vault["id"]?.AsString(), out var id)
            && vault["name"]?.AsString() is { } name && vault["kind"]?.AsString() is { } kind
            ? new Vault(id, name, Vault.ParseKind(kind))
            : throw new LocalVaultException(LocalVaultError.Unreadable);

    private void Notify(ObjectId? vaultId) => Changed?.Invoke(this, new VaultChangedEventArgs(vaultId));
}
