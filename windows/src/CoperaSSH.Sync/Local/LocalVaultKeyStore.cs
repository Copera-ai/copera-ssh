using CoperaSSH.Crypto;

namespace CoperaSSH.Sync;

/// <summary>Holds the random 256-bit key that encrypts the vaults of this PC at rest.</summary>
public interface ILocalVaultKeyStore
{
    /// <summary><c>null</c> only when there is none: a key that cannot be read throws. The caller disposes it.</summary>
    SecretBytes? LoadKey();

    void SaveKey(SecretBytes key);

    void DeleteKey();
}

/// <summary>For tests and previews.</summary>
public sealed class InMemoryLocalVaultKeyStore : ILocalVaultKeyStore, IDisposable
{
    private readonly Lock _gate = new();
    private SecretBytes? _key;

    public SecretBytes? LoadKey()
    {
        lock (_gate)
        {
            return _key?.Copy();
        }
    }

    public void SaveKey(SecretBytes key)
    {
        ArgumentNullException.ThrowIfNull(key);
        lock (_gate)
        {
            _key?.Dispose();
            _key = key.Copy();
        }
    }

    public void DeleteKey()
    {
        lock (_gate)
        {
            _key?.Dispose();
            _key = null;
        }
    }

    public void Dispose() => DeleteKey();
}
