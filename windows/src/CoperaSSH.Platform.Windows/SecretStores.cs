using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using CoperaSSH.Api;
using CoperaSSH.Crypto;
using CoperaSSH.Sync;

namespace CoperaSSH.Platform.Windows;

/// <summary>The OAuth tokens. They only authenticate: they open no key.</summary>
internal sealed class ProtectedTokenStore(SecretFolder folder) : ITokenStore
{
    // Protocol constants, not branding, here and below: renaming a file loses what is stored.
    private const string FileName = "oauth-tokens";

    public AuthTokens? Load()
    {
        try
        {
            using var stored = folder.Read(FileName);
            return stored is null ? null : JsonSerializer.Deserialize(stored.Span, StoreJsonContext.Default.AuthTokens);
        }
        catch (Exception exception) when (exception is JsonException or SecretStoreException { InnerException: CryptographicException })
        {
            return null; // Nothing is lost: signing in again makes new ones, and the keys and the cache are apart.
        }
    }

    public void Save(AuthTokens tokens)
    {
        var json = JsonSerializer.SerializeToUtf8Bytes(tokens, StoreJsonContext.Default.AuthTokens);
        folder.Write(FileName, json);
        CryptographicOperations.ZeroMemory(json);
    }

    public void Clear() => folder.Delete(FileName);
}

/// <summary>The key of the vaults without an account.</summary>
internal sealed class ProtectedLocalVaultKeyStore(SecretFolder folder) : ILocalVaultKeyStore
{
    private const string FileName = "local-vault-key";

    public SecretBytes? LoadKey()
    {
        try
        {
            return folder.Read(FileName);
        }
        catch (SecretStoreException exception)
        {
            // Refused by DPAPI: another Windows account or PC. Anything else is the disk.
            throw new LocalVaultException(
                exception.InnerException is CryptographicException ? LocalVaultError.KeyMismatch : LocalVaultError.Unreadable, exception);
        }
    }

    public void SaveKey(SecretBytes key)
    {
        ArgumentNullException.ThrowIfNull(key);
        folder.Write(FileName, key.Span);
    }

    public void DeleteKey() => folder.Delete(FileName);
}

/// <summary>
/// The MK and the device key. The device key is made in the TPM when there is a usable one, and then only its name is kept
/// here; else the file has the key itself.
/// </summary>
internal sealed class ProtectedKeyStore(SecretFolder folder, Action<string>? log = null) : IKeyStore
{
    private const string AccountFile = "account-key";
    private const string DeviceFile = "device-key";
    private const byte SoftwareKey = 1;

    private readonly Lock _gate = new();

    public IDeviceKey GenerateDeviceKey()
    {
        if (OperatingSystem.IsWindows() && TpmDeviceKey.TryCreate(log) is { } hardware)
        {
            return hardware;
        }

        log?.Invoke("device key: software, protected with DPAPI");
        return SoftwareDeviceKey.Generate();
    }

    public IDeviceKey? LoadDeviceKey()
    {
        lock (_gate)
        {
            using var stored = folder.Read(DeviceFile);
            if (stored is null)
            {
                return null;
            }

            if (TpmNameOf(stored.Span) is { } name)
            {
                return OperatingSystem.IsWindows() ? TpmDeviceKey.Open(name, (KeyDerivation)stored.Span[0]) : throw Damaged();
            }

            try
            {
                return stored.Span is [SoftwareKey, .. var scalar] ? SoftwareDeviceKey.FromScalar(scalar) : throw Damaged();
            }
            catch (VaultCryptoException exception)
            {
                throw new SecretStoreException(DeviceFile, exception);
            }
        }
    }

    public void SaveDeviceKey(IDeviceKey key)
    {
        lock (_gate)
        {
            var previous = StoredTpmName();
            string? name = null;
            if (OperatingSystem.IsWindows() && key is TpmDeviceKey hardware)
            {
                name = hardware.Name;
                folder.Write(DeviceFile, [(byte)hardware.Derivation, .. Encoding.UTF8.GetBytes(name)]);
                hardware.Keep();
            }
            else
            {
                using var scalar = key is SoftwareDeviceKey software
                    ? software.ExportScalar()
                    : throw new ArgumentException("not a key of this store", nameof(key));
                using var record = SecretBytes.Consume([SoftwareKey, .. scalar.Span]);
                folder.Write(DeviceFile, record.Span);
            }

            if (previous != name)
            {
                DeleteFromTpm(previous);
            }
        }
    }

    public StoredAccountKey? LoadAccountKey()
    {
        lock (_gate)
        {
            using var stored = folder.Read(AccountFile);
            if (stored is null)
            {
                return null;
            }

            const int KeyStart = 2 * ObjectId.ByteCount;
            return stored.Length == KeyStart + Protocol.KeySize
                ? new StoredAccountKey(
                    ObjectId.FromBytes(stored.Span[..ObjectId.ByteCount]), ObjectId.FromBytes(stored.Span[ObjectId.ByteCount..KeyStart]),
                    new AccountKey(stored.Span[KeyStart..]))
                : throw Damaged();
        }
    }

    public void SaveAccountKey(StoredAccountKey key)
    {
        ArgumentNullException.ThrowIfNull(key);
        using var secret = key.AccountKey.Export();
        using var record = SecretBytes.Consume([.. key.UserId.ToByteArray(), .. key.DeviceId.ToByteArray(), .. secret.Span]);
        lock (_gate)
        {
            folder.Write(AccountFile, record.Span);
        }
    }

    public void DeleteAll()
    {
        lock (_gate)
        {
            folder.Delete(AccountFile);
            DeleteFromTpm(StoredTpmName());
            folder.Delete(DeviceFile);
        }
    }

    private static string? TpmNameOf(ReadOnlySpan<byte> record) =>
        record is [(byte)KeyDerivation.Hmac or (byte)KeyDerivation.RawSecret, .. var name] ? Encoding.UTF8.GetString(name) : null;

    private static void DeleteFromTpm(string? name)
    {
        if (name is not null && OperatingSystem.IsWindows())
        {
            TpmDeviceKey.Delete(name);
        }
    }

    private static SecretStoreException Damaged() => new("unexpected contents");

    /// <summary>Only to delete it, so a file that does not open counts as none.</summary>
    private string? StoredTpmName()
    {
        try
        {
            using var stored = folder.Read(DeviceFile);
            return stored is null ? null : TpmNameOf(stored.Span);
        }
        catch (SecretStoreException exception) when (exception.InnerException is CryptographicException)
        {
            return null;
        }
    }
}

[JsonSerializable(typeof(AuthTokens))]
internal sealed partial class StoreJsonContext : JsonSerializerContext;
