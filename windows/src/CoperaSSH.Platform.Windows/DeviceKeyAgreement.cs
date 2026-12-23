using System.Security.Cryptography;
using CoperaSSH.Crypto;

namespace CoperaSSH.Platform.Windows;

/// <summary>How a TPM key does the HKDF of <see cref="IDeviceKey.DeriveKey"/>. The values are stored: never change them.</summary>
internal enum KeyDerivation : byte
{
    /// <summary>
    /// CNG's "HMAC" derivation is HKDF-Extract, so the shared secret stays inside the provider; HKDF-Expand follows here.
    /// </summary>
    Hmac = 2,

    /// <summary>The second choice, for a TPM that refuses the first: the shared secret comes out, for a moment.</summary>
    RawSecret = 3,
}

/// <summary>The derivation itself, the same on every system, so it is tested without a TPM.</summary>
internal static class DeviceKeyAgreement
{
    internal static SecretBytes Derive(
        ECDiffieHellman key, KeyDerivation derivation, ReadOnlySpan<byte> peerPublicKey, ReadOnlySpan<byte> salt, ReadOnlySpan<byte> info)
    {
        var peer = P256PublicKey.Validate(peerPublicKey);
        using var other = ECDiffieHellman.Create(new ECParameters
        {
            Curve = ECCurve.NamedCurves.nistP256,
            Q = new ECPoint { X = peer[1..33], Y = peer[33..] },
        });
        Span<byte> derived = stackalloc byte[Protocol.KeySize];
        if (derivation == KeyDerivation.Hmac)
        {
            using var extracted = SecretBytes.Consume(key.DeriveKeyFromHmac(other.PublicKey, HashAlgorithmName.SHA256, salt.ToArray()));
            HKDF.Expand(HashAlgorithmName.SHA256, extracted.Span, derived, info);
        }
        else
        {
            using var secret = SecretBytes.Consume(key.DeriveRawSecretAgreement(other.PublicKey));
            HKDF.DeriveKey(HashAlgorithmName.SHA256, secret.Span, derived, salt, info);
        }

        return SecretBytes.Consume(derived);
    }
}
