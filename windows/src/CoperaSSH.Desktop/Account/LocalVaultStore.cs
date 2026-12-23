using CoperaSSH.Crypto;
using CoperaSSH.Sync;

namespace CoperaSSH.Desktop;

/// <summary>How to open the vaults of this PC, and how to give up on those that do not open.</summary>
/// <param name="Open">Reads the disk. Throws a <see cref="LocalVaultException"/> when they are there and do not open.</param>
/// <param name="Delete">Removes them and their key, for good.</param>
public sealed record LocalVaultStore(Func<ILocalVaults> Open, Action Delete)
{
    public static LocalVaultStore OnDisk(string directory, ILocalVaultKeyStore keys) =>
        new(() => new StoredLocalVaults(directory, keys), () => LocalVaultRepository.DeleteStore(directory, keys));
}
