using System.Numerics;
using System.Security.Cryptography;
using CoperaSSH.Crypto;
using Org.BouncyCastle.Asn1.X9;
using Org.BouncyCastle.Math.EC.Rfc8032;

namespace CoperaSSH.Keys;

/// <summary>
/// A decrypted, validated private key. The secret part is held as the OpenSSH field encoding (what follows the key type in
/// an openssh-key-v1 private section) and zeroed on <see cref="Dispose"/>.
/// </summary>
public sealed class SshPrivateKey : IDisposable
{
    private const int MinRsaBits = 1024; // OpenSSH refuses smaller moduli.
    private const int MaxRsaBits = 16_384;
    private const int MaxRsaExponentBytes = 8;

    private readonly byte[] _publicKeyBlob;

    private SshPrivateKey(SshKeyAlgorithm algorithm, byte[] publicKeyBlob, SecretBytes privateFields, string comment)
    {
        Algorithm = algorithm;
        _publicKeyBlob = publicKeyBlob;
        PrivateFields = privateFields;
        Comment = comment;
    }

    public SshKeyAlgorithm Algorithm { get; }

    /// <summary>The SSH wire form of the public key; fingerprints hash it.</summary>
    public ReadOnlyMemory<byte> PublicKeyBlob => _publicKeyBlob;

    public string Comment { get; set; }

    /// <summary>The <c>authorized_keys</c> line: type, base64 blob, and the comment if there is one.</summary>
    public string AuthorizedKeysLine => $"{Algorithm.Name()} {Convert.ToBase64String(_publicKeyBlob)} {Comment}".TrimEnd();

    public string FingerprintSha256 => SshFingerprint.Sha256(_publicKeyBlob);

    public string FingerprintMd5 => SshFingerprint.Md5(_publicKeyBlob);

    internal SecretBytes PrivateFields { get; }

    public static SshPrivateKey Generate(SshKeyGenerationType type, string comment = "") => SshKeyException.Wrap(() => type switch
    {
        SshKeyGenerationType.Ed25519 => GenerateEd25519(comment),
        SshKeyGenerationType.EcdsaP256 => GenerateEcdsa(SshKeyAlgorithm.EcdsaP256, comment),
        SshKeyGenerationType.EcdsaP384 => GenerateEcdsa(SshKeyAlgorithm.EcdsaP384, comment),
        SshKeyGenerationType.EcdsaP521 => GenerateEcdsa(SshKeyAlgorithm.EcdsaP521, comment),
        SshKeyGenerationType.Rsa2048 => GenerateRsa(2048, comment),
        SshKeyGenerationType.Rsa4096 => GenerateRsa(4096, comment),
        _ => throw new ArgumentOutOfRangeException(nameof(type)),
    });

    /// <summary>
    /// The OpenSSH private key text, the form the vault stores (docs/E2E.md §8.2). With a passphrase it is encrypted as
    /// <c>ssh-keygen</c> does: bcrypt with 16 rounds and aes256-ctr.
    /// </summary>
    public string ToOpenSshText(string? passphrase = null) => SshKeyException.Wrap(() => OpenSshKeyFormat.Export(this, passphrase));

    public void Dispose() => PrivateFields.Dispose();

    public override string ToString() => $"SshPrivateKey({Algorithm.Name()}, {FingerprintSha256})";

    internal SshPrivateKey Copy() => new(Algorithm, _publicKeyBlob, PrivateFields.Copy(), Comment);

    /// <param name="expectedPublic">Compared with the derived public key; empty when the file has none.</param>
    internal static SshPrivateKey FromEd25519(ReadOnlySpan<byte> seed, ReadOnlySpan<byte> expectedPublic, string comment)
    {
        if (seed.Length != Ed25519.SecretKeySize)
        {
            throw Invalid("ed25519 seed must be 32 bytes");
        }

        var derived = Ed25519Public(seed);
        if (!expectedPublic.IsEmpty && !expectedPublic.SequenceEqual(derived))
        {
            throw Invalid("ed25519 private key does not match its public key");
        }

        using var fields = new SshWireWriter();
        fields.String(derived);
        fields.UInt32((uint)(seed.Length + derived.Length));
        fields.Raw(seed);
        fields.Raw(derived);
        using var blob = new SshWireWriter();
        blob.String(SshKeyAlgorithm.Ed25519.Name());
        blob.String(derived);
        return new SshPrivateKey(SshKeyAlgorithm.Ed25519, blob.ToArray(), fields.ToSecret(), comment);
    }

    /// <param name="scalar">Big-endian, any width.</param>
    /// <param name="expectedPoint">Uncompressed point compared with the derived one; empty when the file has none.</param>
    internal static SshPrivateKey FromEcdsa(
        SshKeyAlgorithm algorithm, ReadOnlySpan<byte> scalar, ReadOnlySpan<byte> expectedPoint, string comment)
    {
        var point = EcdsaPublic(algorithm, scalar);
        if (!expectedPoint.IsEmpty && !expectedPoint.SequenceEqual(point))
        {
            throw Invalid("ECDSA private key does not match its public point");
        }

        using var fields = new SshWireWriter();
        fields.String(algorithm.CurveName());
        fields.String(point);
        fields.MPInt(scalar);
        using var blob = new SshWireWriter();
        blob.String(algorithm.Name());
        blob.String(algorithm.CurveName());
        blob.String(point);
        return new SshPrivateKey(algorithm, blob.ToArray(), fields.ToSecret(), comment);
    }

    /// <summary>Checks sizes and n = p·q, which catches a wrong decryption or a mangled file.</summary>
    /// <param name="inverseQ">q⁻¹ mod p.</param>
    internal static SshPrivateKey FromRsa(
        ReadOnlySpan<byte> n, ReadOnlySpan<byte> e, ReadOnlySpan<byte> d, ReadOnlySpan<byte> inverseQ, ReadOnlySpan<byte> p,
        ReadOnlySpan<byte> q, string comment)
    {
        static BigInteger Number(ReadOnlySpan<byte> bytes) => new(bytes, isUnsigned: true, isBigEndian: true);

        var modulus = Number(n);
        if (modulus.GetBitLength() is < MinRsaBits or > MaxRsaBits)
        {
            throw Invalid("RSA keys must have 1024 to 16384 bits");
        }

        if (KeyText.TrimZeros(e).Length is 0 or > MaxRsaExponentBytes)
        {
            throw Invalid("bad RSA public exponent");
        }

        if (KeyText.TrimZeros(d).IsEmpty || KeyText.TrimZeros(inverseQ).IsEmpty)
        {
            throw Invalid("RSA field is zero");
        }

        // The length check first: a hostile file could hold primes of megabytes.
        if (p.Length > n.Length + 1 || q.Length > n.Length + 1 || Number(p) * Number(q) != modulus)
        {
            throw Invalid("RSA primes do not match the modulus");
        }

        using var fields = new SshWireWriter();
        fields.MPInt(n);
        fields.MPInt(e);
        fields.MPInt(d);
        fields.MPInt(inverseQ);
        fields.MPInt(p);
        fields.MPInt(q);
        using var blob = new SshWireWriter();
        blob.String(SshKeyAlgorithm.Rsa.Name());
        blob.MPInt(e);
        blob.MPInt(n);
        return new SshPrivateKey(SshKeyAlgorithm.Rsa, blob.ToArray(), fields.ToSecret(), comment);
    }

    /// <summary>Reads the key type and the private fields, in OpenSSH order. The comment follows them.</summary>
    internal static SshPrivateKey Read(ref SshWireReader reader)
    {
        var algorithm = SshKeyAlgorithms.Parse(reader.Text());
        switch (algorithm)
        {
            case SshKeyAlgorithm.Ed25519:
                var publicKey = reader.String();
                var secret = reader.String();
                if (publicKey.Length != Ed25519.PublicKeySize || secret.Length != Ed25519.SecretKeySize + Ed25519.PublicKeySize
                    || !secret[Ed25519.SecretKeySize..].SequenceEqual(publicKey))
                {
                    throw Invalid("ed25519 field sizes");
                }

                return FromEd25519(secret[..Ed25519.SecretKeySize], publicKey, reader.LenientText());
            case SshKeyAlgorithm.Rsa:
                return FromRsa(
                    reader.MPInt(), reader.MPInt(), reader.MPInt(), reader.MPInt(), reader.MPInt(), reader.MPInt(), reader.LenientText());
            default:
                if (reader.Text() != algorithm.CurveName())
                {
                    throw Invalid("ECDSA curve name mismatch");
                }

                var point = reader.String();
                return FromEcdsa(algorithm, reader.MPInt(), point, reader.LenientText());
        }
    }

    internal static byte[] Ed25519Public(ReadOnlySpan<byte> seed)
    {
        var publicKey = new byte[Ed25519.PublicKeySize];
        Ed25519.GeneratePublicKey(seed, publicKey);
        return publicKey;
    }

    private static SshPrivateKey GenerateEd25519(string comment)
    {
        using var seed = SecretBytes.Random(Ed25519.SecretKeySize);
        return FromEd25519(seed.Span, default, comment);
    }

    private static SshPrivateKey GenerateEcdsa(SshKeyAlgorithm algorithm, string comment)
    {
        using var ecdsa = ECDsa.Create(Curve(algorithm).Curve);
        var scalar = ecdsa.ExportParameters(includePrivateParameters: true).D!;
        try
        {
            return FromEcdsa(algorithm, scalar, default, comment);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(scalar);
        }
    }

    private static SshPrivateKey GenerateRsa(int bits, string comment)
    {
        using var rsa = RSA.Create(bits);
        var key = rsa.ExportParameters(includePrivateParameters: true);
        try
        {
            return FromRsa(key.Modulus, key.Exponent, key.D, key.InverseQ, key.P, key.Q, comment);
        }
        finally
        {
            foreach (var secret in new[] { key.D, key.P, key.Q, key.DP, key.DQ, key.InverseQ })
            {
                CryptographicOperations.ZeroMemory(secret);
            }
        }
    }

    /// <summary>The uncompressed point (<c>04 ‖ X ‖ Y</c>) of a private scalar.</summary>
    private static byte[] EcdsaPublic(SshKeyAlgorithm algorithm, ReadOnlySpan<byte> scalar)
    {
        var (curve, name, size) = Curve(algorithm);
        var trimmed = KeyText.TrimZeros(scalar);
        if (trimmed.IsEmpty || trimmed.Length > size)
        {
            throw Invalid("ECDSA private scalar out of range");
        }

        var padded = new byte[size];
        trimmed.CopyTo(padded.AsSpan(size - trimmed.Length));
        try
        {
            // Not every platform checks this: macOS takes a scalar past the order of the curve.
            var order = ECNamedCurveTable.GetByName(name).N.ToByteArrayUnsigned();
            if (padded.AsSpan().SequenceCompareTo(order) >= 0)
            {
                throw Invalid("ECDSA private scalar out of range");
            }

            using var ecdsa = ECDsa.Create(new ECParameters { Curve = curve, D = padded });
            var point = ecdsa.ExportParameters(includePrivateParameters: false).Q;
            return [4, .. point.X!, .. point.Y!];
        }
        catch (CryptographicException exception)
        {
            throw new SshKeyException(SshKeyError.InvalidKey, "ECDSA private scalar out of range", exception);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(padded);
        }
    }

    private static (ECCurve Curve, string Name, int Size) Curve(SshKeyAlgorithm algorithm) => algorithm switch
    {
        SshKeyAlgorithm.EcdsaP256 => (ECCurve.NamedCurves.nistP256, "P-256", 32),
        SshKeyAlgorithm.EcdsaP384 => (ECCurve.NamedCurves.nistP384, "P-384", 48),
        SshKeyAlgorithm.EcdsaP521 => (ECCurve.NamedCurves.nistP521, "P-521", 66),
        _ => throw new ArgumentOutOfRangeException(nameof(algorithm)),
    };

    private static SshKeyException Invalid(string why) => new(SshKeyError.InvalidKey, why);
}
