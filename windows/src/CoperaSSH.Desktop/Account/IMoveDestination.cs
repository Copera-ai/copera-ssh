using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Sync;

namespace CoperaSSH.Desktop;

/// <summary>The account's vaults, as <see cref="LocalVaultMove"/> needs them.</summary>
internal interface IMoveDestination
{
    Task<IReadOnlyList<Vault>> GetVaultsAsync();

    Task<VaultSnapshot> GetSnapshotAsync(ObjectId vaultId);

    /// <summary>The personal vault of the member who is signed in: by its kind and its owner.</summary>
    Task<Vault?> GetPersonalAsync();

    /// <summary>The vault was pulled in this run, and the server is there.</summary>
    bool IsUpToDate(ObjectId vaultId);

    Task<ArrivalReport> GetArrivalAsync(ObjectId vaultId, IReadOnlyCollection<ItemId> ids);

    /// <summary>Sends these again after the server refused them.</summary>
    Task SendAgainAsync(ObjectId vaultId, IReadOnlyCollection<ItemId> ids);

    /// <summary>
    /// Saves an item that is at <paramref name="version"/> (<c>null</c>: not there), and returns its new one. It gives way to
    /// what others write.
    /// </summary>
    Task<string?> AddAsync(VaultItem item, string? version);

    Task AddTagAsync(string tag, ObjectId vaultId);

    Task<Vault> CreateSharedVaultAsync(string name);

    /// <summary>Asked from the server each time.</summary>
    Task<VaultStanding> GetStandingAsync(ObjectId vaultId);
}

/// <summary>The account that is signed in.</summary>
internal sealed class AccountMoveDestination(SyncedVaultRepository account) : IMoveDestination
{
    public Task<IReadOnlyList<Vault>> GetVaultsAsync() => account.GetVaultsAsync();

    public Task<VaultSnapshot> GetSnapshotAsync(ObjectId vaultId) => account.GetSnapshotAsync(vaultId);

    public async Task<Vault?> GetPersonalAsync() => (await account.GetVaultsAsync()).FirstOrDefault(vault =>
        vault.Kind == VaultKind.Personal && account.GetInfo(vault.Id) is { Kind: ApiVaultKind.Personal, Me.Role: ApiRole.Owner });

    public bool IsUpToDate(ObjectId vaultId) => account.GetStatus(vaultId)?.Phase.Kind == VaultPhaseKind.Synced;

    public Task<ArrivalReport> GetArrivalAsync(ObjectId vaultId, IReadOnlyCollection<ItemId> ids) => account.GetArrivalAsync(vaultId, ids);

    public Task SendAgainAsync(ObjectId vaultId, IReadOnlyCollection<ItemId> ids) => account.SendOrphanedChangesAsync(vaultId, only: ids);

    public Task<string?> AddAsync(VaultItem item, string? version) => account.AddAsync(item, version);

    public Task AddTagAsync(string tag, ObjectId vaultId) => account.AddTagAsync(tag, vaultId);

    public Task<Vault> CreateSharedVaultAsync(string name) => account.CreateSharedVaultAsync(name);

    public Task<VaultStanding> GetStandingAsync(ObjectId vaultId) => account.GetStandingAsync(vaultId);
}
