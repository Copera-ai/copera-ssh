using CoperaSSH.Crypto;

namespace CoperaSSH.Core;

public enum VaultRepositoryError
{
    VaultNotFound,
    ItemNotFound,

    /// <summary>A <c>ParentId</c> or <c>KeyId</c> that is not an item of the right kind in the same vault.</summary>
    InvalidReference,

    /// <summary>Saving the group would make it its own ancestor.</summary>
    Cycle,

    /// <summary>The caller may not write to this vault ("can view" members).</summary>
    ReadOnly,
}

/// <summary>An edit a repository refused. Nothing was written. The message is fit for the user.</summary>
public sealed class VaultRepositoryException : Exception
{
    public VaultRepositoryException(VaultRepositoryError error, ItemId? itemId = null)
        : base(error switch
        {
            VaultRepositoryError.VaultNotFound => "That vault is not available.",
            VaultRepositoryError.ItemNotFound => "That item no longer exists.",
            VaultRepositoryError.InvalidReference => "A referenced group or key is not in this vault.",
            VaultRepositoryError.Cycle => "A group cannot be inside itself.",
            VaultRepositoryError.ReadOnly => "You can only view this vault.",
            _ => throw new ArgumentOutOfRangeException(nameof(error)),
        })
    {
        Error = error;
        ItemId = itemId;
    }

    public VaultRepositoryError Error { get; }

    /// <summary>The item or reference at fault, when there is one.</summary>
    public ItemId? ItemId { get; }
}

/// <summary>Something changed: re-read the snapshot of <see cref="VaultId"/>, or the vault list when it is <c>null</c>.</summary>
public sealed class VaultChangedEventArgs(ObjectId? vaultId) : EventArgs
{
    public ObjectId? VaultId { get; } = vaultId;
}

/// <summary>
/// The storage seam: in memory here, over the encrypted cache and the sync engine later. Rules every implementation keeps
/// are those of <see cref="VaultSnapshot"/> and <see cref="VaultTransfer"/>, and:
/// items are addressed by vault and item id, references never cross vaults, and unknown kinds and fields round-trip
/// untouched. Safe to call from any thread.
/// </summary>
public interface IVaultRepository
{
    /// <summary>Raised after a change, on any thread.</summary>
    event EventHandler<VaultChangedEventArgs>? Changed;

    Task<IReadOnlyList<Vault>> GetVaultsAsync();

    Task<VaultSnapshot> GetSnapshotAsync(ObjectId vaultId);

    /// <summary>Creates or replaces an item, after validating its references.</summary>
    Task SaveAsync(VaultItem item);

    Task RemoveAsync(IReadOnlyList<ItemId> ids, ObjectId vaultId);

    /// <summary>Copies or moves items. Returns old id to new id for everything written.</summary>
    Task<IReadOnlyDictionary<ItemId, ItemId>> TransferAsync(TransferRequest request);

    Task AddTagAsync(string tag, ObjectId vaultId);

    Task RenameTagAsync(string tag, string newName, ObjectId vaultId);

    Task DeleteTagAsync(string tag, ObjectId vaultId);
}
