using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

/// <summary>Vaults that stay on this PC. The app manages them itself: there is no server to do it.</summary>
public interface ILocalVaultRepository : IVaultRepository, IDisposable
{
    Task AddVaultAsync(Vault vault);

    Task RenameVaultAsync(ObjectId vaultId, string name);

    Task DeleteVaultAsync(ObjectId vaultId);

    /// <summary>Another value after every change of an item, also after a restart. It tells nothing about what is in it.</summary>
    Task<IReadOnlyDictionary<ItemId, string>> GetItemVersionsAsync(ObjectId vaultId);

    /// <summary>Deletes every vault, the file and its key. The repository is of no use afterwards.</summary>
    Task WipeAsync();
}
