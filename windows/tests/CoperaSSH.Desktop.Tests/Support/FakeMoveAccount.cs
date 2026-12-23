using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Sync;

namespace CoperaSSH.Desktop.Tests;

/// <summary>An account whose server may be offline or refuse items. <see cref="Shown"/> is what this PC shows of it.</summary>
internal sealed class FakeMoveAccount : IMoveDestination
{
    private readonly HashSet<ItemId> _queued = [];
    private readonly HashSet<ItemId> _refused = [];
    private readonly HashSet<ItemId> _accepted = [];
    private readonly Dictionary<ItemId, VaultItem> _server = [];
    private readonly Dictionary<ItemId, VaultItem> _overtaking = [];
    private readonly Dictionary<ObjectId, VaultStanding> _standings = [];

    /// <summary>Every one that was shown: its place is its version.</summary>
    private readonly List<JsonObject> _contents = [];

    internal FakeMoveAccount() => Shown = new InMemoryVaultRepository(Personal);

    internal Vault Personal { get; } = new(ObjectId.NewId(), "Personal", VaultKind.Personal);

    internal InMemoryVaultRepository Shown { get; }

    internal int Writes { get; private set; }

    internal bool IsOffline { get; set; }

    /// <summary>Whose a vault is cannot be read.</summary>
    internal bool IsMute { get; set; }

    internal IReadOnlyCollection<ItemId> Refuses { get; set; } = [];

    /// <summary>The next vault is made, and the answer does not come.</summary>
    internal bool LosesNextVault { get; set; }

    internal bool FailsNextVault { get; set; }

    internal void Set(ObjectId vaultId, VaultStanding standing) => _standings[vaultId] = standing;

    /// <summary>Someone shares a vault with this member.</summary>
    internal Vault Receive(string name)
    {
        var vault = new Vault(ObjectId.NewId(), name, VaultKind.Shared);
        Shown.AddVault(vault);
        Set(vault.Id, new VaultStanding(IsOwner: false, IsShared: true, IsUntouched: false));
        return vault;
    }

    /// <summary>Somebody else writes this item before the next round of sync reaches the server.</summary>
    internal void Overtake(VaultItem item) => _overtaking[item.Id] = item;

    /// <summary>One round of sync.</summary>
    internal async Task SyncAsync()
    {
        if (IsOffline)
        {
            return;
        }

        foreach (var (id, item) in _overtaking.Where(item => _queued.Remove(item.Key)).ToList())
        {
            _accepted.Add(id);
            _server[id] = item;
            await Shown.SaveAsync(item);
        }

        _overtaking.Clear();
        _refused.UnionWith(_queued.Intersect(Refuses));
        var taken = _queued.Except(Refuses).ToList();
        _accepted.UnionWith(taken);
        _queued.Clear();
        foreach (var vault in await Shown.GetVaultsAsync())
        {
            var items = (await Shown.GetSnapshotAsync(vault.Id)).Items;
            foreach (var id in taken.Where(items.ContainsKey))
            {
                _server[id] = items[id];
            }
        }
    }

    internal async Task DiscardAsync()
    {
        await ForgetAsync(_refused);
        _refused.Clear();
    }

    /// <summary>What a forced sign-out does to changes that were not sent.</summary>
    internal async Task ForgetUnsentAsync()
    {
        await ForgetAsync([.. _queued, .. _refused]);
        _queued.Clear();
        _refused.Clear();
    }

    internal async Task<VaultSnapshot> PersonalAsync() => await Shown.GetSnapshotAsync(Personal.Id);

    public Task<IReadOnlyList<Vault>> GetVaultsAsync() => Shown.GetVaultsAsync();

    public Task<VaultSnapshot> GetSnapshotAsync(ObjectId vaultId) => Shown.GetSnapshotAsync(vaultId);

    public Task<Vault?> GetPersonalAsync() => Task.FromResult<Vault?>(Personal);

    public bool IsUpToDate(ObjectId vaultId) => !IsOffline;

    public async Task<ArrivalReport> GetArrivalAsync(ObjectId vaultId, IReadOnlyCollection<ItemId> ids)
    {
        var snapshot = await Shown.GetSnapshotAsync(vaultId);
        var unknown = ids.Except(_queued).Except(_refused).Except(_accepted).ToList();
        return new ArrivalReport(
            [.. _queued.Intersect(ids).Except(_refused), .. IsOffline ? unknown : []], [.. _refused.Intersect(ids)], IsOffline ? [] : unknown)
        {
            Versions = ids.Where(snapshot.Items.ContainsKey).ToDictionary(id => id, id => VersionOf(snapshot, id)!),
        };
    }

    public Task SendAgainAsync(ObjectId vaultId, IReadOnlyCollection<ItemId> ids)
    {
        _refused.ExceptWith(ids);
        _queued.UnionWith(ids);
        return Task.CompletedTask;
    }

    public async Task<string?> AddAsync(VaultItem item, string? version)
    {
        if (VersionOf(await Shown.GetSnapshotAsync(item.VaultId), item.Id) != version)
        {
            return null;
        }

        await SaveAsync(item);
        return VersionOf(await Shown.GetSnapshotAsync(item.VaultId), item.Id);
    }

    internal async Task SaveAsync(VaultItem item)
    {
        await Shown.SaveAsync(item);
        Writes++;
        _queued.Add(item.Id);
        _refused.Remove(item.Id);
    }

    public Task AddTagAsync(string tag, ObjectId vaultId) => Shown.AddTagAsync(tag, vaultId);

    public Task<Vault> CreateSharedVaultAsync(string name)
    {
        if (IsOffline || FailsNextVault)
        {
            FailsNextVault = false;
            throw new InvalidOperationException("injected");
        }

        var vault = new Vault(ObjectId.NewId(), name, VaultKind.Shared);
        Shown.AddVault(vault);
        if (LosesNextVault)
        {
            LosesNextVault = false;
            throw new InvalidOperationException("injected");
        }

        return Task.FromResult(vault);
    }

    public async Task<VaultStanding> GetStandingAsync(ObjectId vaultId)
    {
        if (IsOffline || IsMute)
        {
            throw new InvalidOperationException("injected");
        }

        return _standings.GetValueOrDefault(vaultId)
            ?? new VaultStanding(IsOwner: true, IsShared: false, IsUntouched: (await Shown.GetSnapshotAsync(vaultId)).Items.IsEmpty);
    }

    private string? VersionOf(VaultSnapshot snapshot, ItemId id)
    {
        if (!snapshot.Items.TryGetValue(id, out var item))
        {
            return null;
        }

        var content = ItemDocument.Encode(item);
        if (!_contents.Contains(content))
        {
            _contents.Add(content);
        }

        return $"version {_contents.IndexOf(content)}";
    }

    /// <summary>Shows what the server has again, if it has something.</summary>
    private async Task ForgetAsync(HashSet<ItemId> unsent)
    {
        foreach (var vault in await Shown.GetVaultsAsync())
        {
            await Shown.RemoveAsync([.. unsent.Except(_accepted)], vault.Id);
        }

        foreach (var id in unsent.Where(_server.ContainsKey))
        {
            await Shown.SaveAsync(_server[id]);
        }
    }
}
