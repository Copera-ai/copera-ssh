using System.Runtime.Versioning;
using System.Security.Cryptography;
using CoperaSSH.Crypto;

namespace CoperaSSH.Platform.Windows;

/// <summary>
/// A device key inside the TPM, not exportable, of the current user (docs/E2E.md §5.1). It is deleted when it is disposed
/// before <see cref="Keep"/>, so a setup the user gave up on leaves nothing in the TPM.
/// </summary>
[SupportedOSPlatform("windows")]
internal sealed class TpmDeviceKey : IDeviceKey
{
    private readonly CngKey _key;
    private readonly ECDiffieHellmanCng _agreement;
    private bool _isKept;

    private TpmDeviceKey(string name, CngKey key, KeyDerivation derivation, bool isKept)
    {
        (Name, _key, Derivation, _isKept) = (name, key, derivation, isKept);
        _agreement = new ECDiffieHellmanCng(key);
        var point = _agreement.ExportParameters(includePrivateParameters: false).Q;
        PublicKey = [0x04, .. point.X!, .. point.Y!];
    }

    public byte[] PublicKey { get; }

    /// <summary>Of the key in the Platform Crypto Provider.</summary>
    internal string Name { get; }

    /// <summary>The one that gave the right result when the key was made.</summary>
    internal KeyDerivation Derivation { get; }

    /// <summary>
    /// <c>null</c> without a usable TPM: none, disabled, or one that does not do P-256 key agreement right. The only way to
    /// know is to try, so each new key does a whole derivation against a software one; a key that fails is deleted.
    /// </summary>
    internal static TpmDeviceKey? TryCreate(Action<string>? log)
    {
        foreach (var derivation in (KeyDerivation[])[KeyDerivation.Hmac, KeyDerivation.RawSecret])
        {
            CngKey? key = null;
            try
            {
                var name = $"{Protocol.KeyStoreName}.device.{Guid.NewGuid():N}";
                key = CngKey.Create(CngAlgorithm.ECDiffieHellmanP256, name, new CngKeyCreationParameters
                {
                    Provider = CngProvider.MicrosoftPlatformCryptoProvider,
                    ExportPolicy = CngExportPolicies.None,
                    KeyUsage = CngKeyUsages.KeyAgreement,
                });
                var created = new TpmDeviceKey(name, key, derivation, isKept: false);
                if (created.DerivesLikeItsPeer())
                {
                    log?.Invoke($"device key: TPM, {derivation} derivation");
                    return created;
                }

                log?.Invoke($"device key: the TPM gave a wrong result with {derivation}");
            }
            catch (Exception exception) when (exception is CryptographicException or SecretStoreException or VaultCryptoException
                or PlatformNotSupportedException)
            {
                var cause = exception.InnerException ?? exception;
                log?.Invoke($"device key: TPM not usable with {derivation}: {cause.GetType().Name} 0x{cause.HResult:X8}");
                if (key is null)
                {
                    return null; // It does not even make keys.
                }
            }

            DeleteQuietly(key);
        }

        return null;
    }

    /// <exception cref="SecretStoreException">The TPM was cleared, or does not answer.</exception>
    internal static TpmDeviceKey Open(string name, KeyDerivation derivation)
    {
        try
        {
            return new TpmDeviceKey(name, CngKey.Open(name, CngProvider.MicrosoftPlatformCryptoProvider), derivation, isKept: true);
        }
        catch (CryptographicException exception)
        {
            throw new SecretStoreException("TPM key", exception);
        }
    }

    internal static void Delete(string name)
    {
        try
        {
            DeleteQuietly(CngKey.Open(name, CngProvider.MicrosoftPlatformCryptoProvider));
        }
        catch (CryptographicException)
        {
            // Gone already, or the TPM does not answer: without the grant on the server the key opens nothing.
        }
    }

    /// <summary>Its name is stored: it stays in the TPM.</summary>
    internal void Keep() => _isKept = true;

    public SecretBytes DeriveKey(ReadOnlySpan<byte> peerPublicKey, ReadOnlySpan<byte> salt, ReadOnlySpan<byte> info)
    {
        try
        {
            return DeviceKeyAgreement.Derive(_agreement, Derivation, peerPublicKey, salt, info);
        }
        catch (CryptographicException exception)
        {
            throw new SecretStoreException("TPM key agreement", exception);
        }
    }

    public void Dispose()
    {
        _agreement.Dispose();
        if (_isKept)
        {
            _key.Dispose();
        }
        else
        {
            DeleteQuietly(_key);
        }
    }

    private bool DerivesLikeItsPeer()
    {
        using var peer = SoftwareDeviceKey.Generate();
        byte[] salt = [.. peer.PublicKey, .. PublicKey];
        using var mine = DeriveKey(peer.PublicKey, salt, "self-test"u8);
        using var theirs = peer.DeriveKey(PublicKey, salt, "self-test"u8);
        return mine.ContentEquals(theirs);
    }

    private static void DeleteQuietly(CngKey key)
    {
        try
        {
            key.Delete(); // Disposes it too.
        }
        catch (CryptographicException)
        {
            key.Dispose();
        }
    }
}
