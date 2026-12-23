using System.Security.Cryptography;

namespace CoperaSSH.Crypto;

/// <summary>A software P-256 key-agreement key, held by the platform. Safe to use from any thread.</summary>
internal sealed class P256PrivateKey : IDisposable
{
    private const int ScalarSize = 32;

    private readonly ECDiffieHellman _key;
    private readonly byte[] _publicKey;
    private readonly Lock _gate = new();

    private P256PrivateKey(ECDiffieHellman key)
    {
        _key = key;
        _publicKey = P256PublicKey.FromPoint(key.ExportParameters(includePrivateParameters: false).Q);
    }

    /// <summary>The curve order n.</summary>
    private static ReadOnlySpan<byte> Order =>
    [
        0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
        0xBC, 0xE6, 0xFA, 0xAD, 0xA7, 0x17, 0x9E, 0x84, 0xF3, 0xB9, 0xCA, 0xC2, 0xFC, 0x63, 0x25, 0x51,
    ];

    /// <summary>65-byte public key (a copy).</summary>
    internal byte[] PublicKey => [.. _publicKey];

    internal static P256PrivateKey Generate() => new(ECDiffieHellman.Create(ECCurve.NamedCurves.nistP256));

    /// <summary>From the 32-byte big-endian scalar <c>d</c>, which must be in 1 … n−1.</summary>
    internal static P256PrivateKey FromScalar(ReadOnlySpan<byte> scalar)
    {
        if (scalar.Length != ScalarSize || !IsInRange(scalar))
        {
            throw VaultCryptoException.InvalidInput("invalid P-256 scalar");
        }

        var d = scalar.ToArray();
        try
        {
            // Q is left out: the platform derives it from d.
            return new P256PrivateKey(ECDiffieHellman.Create(new ECParameters { Curve = ECCurve.NamedCurves.nistP256, D = d }));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(d);
        }
    }

    /// <summary>The ECDH x-coordinate (32 bytes). Only ever used as HKDF input.</summary>
    internal SecretBytes Agree(ReadOnlySpan<byte> peerPublicKey)
    {
        using var peer = ECDiffieHellman.Create(new ECParameters
        {
            Curve = ECCurve.NamedCurves.nistP256,
            Q = P256PublicKey.ToPoint(P256PublicKey.Validate(peerPublicKey)),
        });
        using var peerKey = peer.PublicKey;
        lock (_gate)
        {
            return SecretBytes.Consume(_key.DeriveRawSecretAgreement(peerKey));
        }
    }

    internal SecretBytes ExportScalar()
    {
        lock (_gate)
        {
            return SecretBytes.Consume(_key.ExportParameters(includePrivateParameters: true).D);
        }
    }

    public void Dispose()
    {
        lock (_gate)
        {
            _key.Dispose();
        }
    }

    /// <summary>0 &lt; d &lt; n, without branching on the bytes of d.</summary>
    private static bool IsInRange(ReadOnlySpan<byte> scalar)
    {
        var borrow = 0;
        var any = 0;
        for (var index = ScalarSize - 1; index >= 0; index--)
        {
            borrow = ((scalar[index] - Order[index] - borrow) >> 8) & 1;
            any |= scalar[index];
        }

        return borrow == 1 & any != 0;
    }
}
