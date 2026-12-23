using CoperaSSH.Sync;

namespace CoperaSSH.Desktop;

/// <summary>The vaults of this computer, sealed on its disk. Opening reads the disk: keep it off the UI thread.</summary>
/// <exception cref="LocalVaultException">They are there and do not open.</exception>
public sealed class StoredLocalVaults(string directory, ILocalVaultKeyStore keys) : LocalVaultRepository(directory, keys), ILocalVaults;
