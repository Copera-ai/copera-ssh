namespace CoperaSSH.Crypto;

/// <summary>The MK at rest plus the identity it was verified for (docs/E2E.md §4.5, §5.1).</summary>
/// <param name="UserId">The account.</param>
/// <param name="DeviceId">The server device whose grant (or recovery self-grant) produced the MK.</param>
/// <param name="AccountKey">The MK.</param>
public sealed record StoredAccountKey(ObjectId UserId, ObjectId DeviceId, AccountKey AccountKey);

/// <summary>
/// Persists the device key and the MK (§5.1), under <see cref="Protocol.KeyStoreName"/>. Safe to call from any thread. Every
/// key a store returns belongs to the caller, who disposes it; a store never keeps a key it was given, only its bytes.
/// </summary>
public interface IKeyStore
{
    /// <summary>A new device key, in hardware when possible. It is not kept until <see cref="SaveDeviceKey"/>.</summary>
    IDeviceKey GenerateDeviceKey();

    IDeviceKey? LoadDeviceKey();

    /// <summary>Keeps a key this store generated, replacing the previous one.</summary>
    void SaveDeviceKey(IDeviceKey key);

    StoredAccountKey? LoadAccountKey();

    void SaveAccountKey(StoredAccountKey key);

    /// <summary>Sign-out (§5.5): deletes the MK and the device key.</summary>
    void DeleteAll();
}

/// <summary>Process-local key store for tests and previews.</summary>
public sealed class InMemoryKeyStore : IKeyStore, IDisposable
{
    private readonly Lock _gate = new();
    private SecretBytes? _deviceScalar;
    private (ObjectId UserId, ObjectId DeviceId, SecretBytes Key)? _account;

    public IDeviceKey GenerateDeviceKey() => SoftwareDeviceKey.Generate();

    public IDeviceKey? LoadDeviceKey()
    {
        lock (_gate)
        {
            return _deviceScalar is null ? null : SoftwareDeviceKey.FromScalar(_deviceScalar.Span);
        }
    }

    public void SaveDeviceKey(IDeviceKey key)
    {
        var scalar = key is SoftwareDeviceKey software
            ? software.ExportScalar()
            : throw new ArgumentException("not a key of this store", nameof(key));
        lock (_gate)
        {
            _deviceScalar?.Dispose();
            _deviceScalar = scalar;
        }
    }

    public StoredAccountKey? LoadAccountKey()
    {
        lock (_gate)
        {
            return _account is { } account
                ? new StoredAccountKey(account.UserId, account.DeviceId, new AccountKey(account.Key.Span))
                : null;
        }
    }

    public void SaveAccountKey(StoredAccountKey key)
    {
        ArgumentNullException.ThrowIfNull(key);
        var bytes = key.AccountKey.Export();
        lock (_gate)
        {
            _account?.Key.Dispose();
            _account = (key.UserId, key.DeviceId, bytes);
        }
    }

    public void DeleteAll()
    {
        lock (_gate)
        {
            _deviceScalar?.Dispose();
            _deviceScalar = null;
            _account?.Key.Dispose();
            _account = null;
        }
    }

    public void Dispose() => DeleteAll();
}
