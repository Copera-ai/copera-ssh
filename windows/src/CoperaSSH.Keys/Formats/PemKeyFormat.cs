using System.Diagnostics.CodeAnalysis;
using System.Formats.Asn1;
using System.Security.Cryptography;
using CoperaSSH.Crypto;

namespace CoperaSSH.Keys;

/// <summary>A key body under the old <c>Proc-Type: 4,ENCRYPTED</c> encryption.</summary>
internal sealed record LegacyEncryptedKey(PrivateKeyFormat Format, BlockCipher Cipher, int KeyLength, byte[] Iv, byte[] Data);

/// <summary>A PKCS#8 key under PBES2. <paramref name="Prf"/> <c>null</c> is HMAC-SHA-224.</summary>
internal sealed record EncryptedPkcs8Key(
    byte[] Salt, int Iterations, HashAlgorithmName? Prf, BlockCipher Cipher, int KeyLength, byte[] Iv, byte[] Data);

/// <summary>
/// The key formats of OpenSSL: PKCS#1, SEC1 and PKCS#8 (plain and with PBES2), and the old PEM encryption.
/// </summary>
internal static class PemKeyFormat
{
    private const string Rsa = "1.2.840.113549.1.1.1";
    private const string EcPublicKey = "1.2.840.10045.2.1";
    private const string Ed25519 = "1.3.101.112";
    private const string PrimeField = "1.2.840.10045.1.1";
    private const string Pbes2 = "1.2.840.113549.1.5.13";
    private const string Pbkdf2 = "1.2.840.113549.1.5.12";

    /// <summary>
    /// Which unencrypted structure a DER file holds, from its first two fields. <c>null</c> for one that starts with an
    /// algorithm, as encrypted PKCS#8 does.
    /// </summary>
    internal static PrivateKeyFormat? Detect(ReadOnlyMemory<byte> der)
    {
        var fields = Sequence(der);
        if (!fields.PeekTag().HasSameClassAndValue(Asn1Tag.Integer))
        {
            return null;
        }

        fields.ReadIntegerBytes();
        var second = fields.PeekTag();
        if (second.HasSameClassAndValue(Asn1Tag.Integer))
        {
            return PrivateKeyFormat.Pkcs1;
        }

        return second.HasSameClassAndValue(Asn1Tag.PrimitiveOctetString) ? PrivateKeyFormat.Sec1 : PrivateKeyFormat.Pkcs8;
    }

    internal static SshPrivateKey Decode(PrivateKeyFormat format, ReadOnlyMemory<byte> der) => format switch
    {
        PrivateKeyFormat.Pkcs1 => DecodePkcs1(der),
        PrivateKeyFormat.Sec1 => DecodeSec1(der, null),
        _ => DecodePkcs8(der),
    };

    internal static LegacyEncryptedKey ReadLegacy(PrivateKeyFormat format, PemBlock block)
    {
        if (block.Headers.GetValueOrDefault("DEK-Info")?.Split(',', StringSplitOptions.TrimEntries) is not [var name, var hex]
            || !KeyText.TryHex(hex, out var iv))
        {
            throw Malformed("bad DEK-Info");
        }

        var (cipher, keyLength) = name.ToUpperInvariant() switch
        {
            "AES-128-CBC" => (BlockCipher.Aes, 16),
            "AES-192-CBC" => (BlockCipher.Aes, 24),
            "AES-256-CBC" => (BlockCipher.Aes, 32),
            "DES-EDE3-CBC" => (BlockCipher.TripleDes, 24),
            var other => throw new SshKeyException(SshKeyError.UnsupportedCipher, other),
        };
        return iv.Length == KeyCipher.BlockSize(cipher)
            ? new LegacyEncryptedKey(format, cipher, keyLength, iv, [.. block.Body])
            : throw Malformed("bad DEK-Info");
    }

    internal static SshPrivateKey DecryptLegacy(LegacyEncryptedKey encrypted, string? passphrase)
    {
        using var password = KeyText.Passphrase(passphrase);
        using var key = LegacyKey(password.Span, encrypted.Iv.AsSpan(0, 8), encrypted.KeyLength);
        return DecryptAndDecode(encrypted.Format, encrypted.Cipher, key, encrypted.Iv, encrypted.Data);
    }

    internal static EncryptedPkcs8Key ReadEncryptedPkcs8(ReadOnlyMemory<byte> der)
    {
        var outer = Sequence(der);
        var algorithm = outer.ReadSequence();
        Require(algorithm.ReadObjectIdentifier(), Pbes2, "PKCS#8 encryption");
        var parameters = algorithm.ReadSequence();
        var derivation = parameters.ReadSequence();
        Require(derivation.ReadObjectIdentifier(), Pbkdf2, "PKCS#8 KDF");
        var pbkdf2 = derivation.ReadSequence();
        var salt = pbkdf2.ReadOctetString();
        if (!pbkdf2.TryReadInt32(out var iterations))
        {
            throw new SshKeyException(SshKeyError.UnsupportedCipher, "PBKDF2 iteration count");
        }

        int? statedLength = null;
        if (pbkdf2.HasData && pbkdf2.PeekTag().HasSameClassAndValue(Asn1Tag.Integer))
        {
            statedLength = pbkdf2.TryReadInt32(out var value) ? value : 0;
        }

        HashAlgorithmName? prf = pbkdf2.HasData ? Prf(pbkdf2.ReadSequence().ReadObjectIdentifier()) : HashAlgorithmName.SHA1;
        var encryption = parameters.ReadSequence();
        var (cipher, keyLength) = encryption.ReadObjectIdentifier() switch
        {
            "2.16.840.1.101.3.4.1.2" => (BlockCipher.Aes, 16),
            "2.16.840.1.101.3.4.1.22" => (BlockCipher.Aes, 24),
            "2.16.840.1.101.3.4.1.42" => (BlockCipher.Aes, 32),
            "1.2.840.113549.3.7" => (BlockCipher.TripleDes, 24),
            var other => throw new SshKeyException(SshKeyError.UnsupportedCipher, $"PBES2 cipher {other}"),
        };
        return statedLength is null || statedLength == keyLength
            ? new EncryptedPkcs8Key(salt, iterations, prf, cipher, keyLength, encryption.ReadOctetString(), outer.ReadOctetString())
            : throw Malformed("PBKDF2 key length mismatch");
    }

    internal static SshPrivateKey DecryptPkcs8(EncryptedPkcs8Key encrypted, string? passphrase)
    {
        using var password = KeyText.Passphrase(passphrase);
        using var key = KeyCipher.Pbkdf2(password, encrypted.Salt, encrypted.Iterations, encrypted.Prf, encrypted.KeyLength);
        return DecryptAndDecode(PrivateKeyFormat.Pkcs8, encrypted.Cipher, key, encrypted.Iv, encrypted.Data);
    }

    /// <summary>OpenSSL's <c>EVP_BytesToKey</c> with MD5 and one round: Dᵢ = MD5(Dᵢ₋₁ ‖ password ‖ salt).</summary>
    [SuppressMessage("Security", "CA5351", Justification = "The key derivation of old PEM files, needed to read them.")]
    internal static SecretBytes LegacyKey(ReadOnlySpan<byte> password, ReadOnlySpan<byte> salt, int length)
    {
        var key = new byte[(length + MD5.HashSizeInBytes - 1) / MD5.HashSizeInBytes * MD5.HashSizeInBytes];
        using var md5 = IncrementalHash.CreateHash(HashAlgorithmName.MD5);
        for (var offset = 0; offset < key.Length; offset += MD5.HashSizeInBytes)
        {
            if (offset > 0)
            {
                md5.AppendData(key.AsSpan(offset - MD5.HashSizeInBytes, MD5.HashSizeInBytes));
            }

            md5.AppendData(password);
            md5.AppendData(salt);
            md5.GetHashAndReset(key.AsSpan(offset));
        }

        var result = new SecretBytes(key.AsSpan(0, length));
        CryptographicOperations.ZeroMemory(key);
        return result;
    }

    /// <summary>One wrong key in 256 leaves valid padding: a structure that is broken after decryption also means a wrong passphrase.</summary>
    private static SshPrivateKey DecryptAndDecode(PrivateKeyFormat format, BlockCipher cipher, SecretBytes key, byte[] iv, byte[] data)
    {
        using var plain = KeyCipher.CbcDecrypt(cipher, key.Span, iv, data, pkcs7: true);
        var der = plain.Span.ToArray();
        try
        {
            return Decode(format, der);
        }
        catch (Exception exception) when (exception is AsnContentException or SshKeyException { Error: SshKeyError.InvalidFormat })
        {
            throw new SshKeyException(SshKeyError.WrongPassphrase, inner: exception);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(der);
        }
    }

    /// <summary><c>RSAPrivateKey</c>: version 0, n, e, d, p, q, dP, dQ, q⁻¹.</summary>
    private static SshPrivateKey DecodePkcs1(ReadOnlyMemory<byte> der)
    {
        var fields = Sequence(der);
        if (!fields.TryReadInt32(out var version) || version != 0)
        {
            throw new SshKeyException(SshKeyError.UnsupportedAlgorithm, "multi-prime RSA");
        }

        var n = Magnitude(fields);
        var e = Magnitude(fields);
        var d = Magnitude(fields);
        var p = Magnitude(fields);
        var q = Magnitude(fields);
        Magnitude(fields);
        Magnitude(fields);
        return SshPrivateKey.FromRsa(n, e, d, Magnitude(fields), p, q, "");
    }

    /// <summary><c>ECPrivateKey</c>: version 1, the scalar, [0] the curve, [1] the public point.</summary>
    private static SshPrivateKey DecodeSec1(ReadOnlyMemory<byte> der, SshKeyAlgorithm? curve)
    {
        var fields = Sequence(der);
        if (!fields.TryReadInt32(out var version) || version != 1 || !fields.TryReadPrimitiveOctetString(out var scalar))
        {
            throw Malformed("unsupported ECPrivateKey");
        }

        var parametersTag = new Asn1Tag(TagClass.ContextSpecific, 0, isConstructed: true);
        if (fields.HasData && fields.PeekTag() == parametersTag)
        {
            curve = ReadCurve(fields.ReadSequence(parametersTag));
        }

        var publicTag = new Asn1Tag(TagClass.ContextSpecific, 1, isConstructed: true);
        var point = fields.HasData && fields.PeekTag() == publicTag ? fields.ReadSequence(publicTag).ReadBitString(out _) : [];
        return curve is { } algorithm
            ? SshPrivateKey.FromEcdsa(algorithm, scalar.Span, point, "")
            : throw Malformed("EC key without curve");
    }

    private static SshPrivateKey DecodePkcs8(ReadOnlyMemory<byte> der)
    {
        var fields = Sequence(der);
        fields.ReadIntegerBytes();
        var algorithm = fields.ReadSequence();
        var type = algorithm.ReadObjectIdentifier();
        if (!fields.TryReadPrimitiveOctetString(out var key))
        {
            throw Malformed("bad PKCS#8 key");
        }

        switch (type)
        {
            case Rsa:
                return DecodePkcs1(key);
            case EcPublicKey:
                return DecodeSec1(key, ReadCurve(algorithm));
            case Ed25519:
                // RFC 8410: the seed is an OCTET STRING inside the OCTET STRING.
                return new AsnReader(key, AsnEncodingRules.BER).TryReadPrimitiveOctetString(out var seed)
                    ? SshPrivateKey.FromEd25519(seed.Span, default, "")
                    : throw Malformed("bad Ed25519 key");
            default:
                throw new SshKeyException(SshKeyError.UnsupportedAlgorithm, type);
        }
    }

    /// <summary>
    /// A named curve, or explicit parameters (what <c>ssh-keygen -m PEM</c> writes on macOS), recognised by their prime. The
    /// check of the public point then proves that the curve is the NIST one.
    /// </summary>
    private static SshKeyAlgorithm ReadCurve(AsnReader parameters)
    {
        string curve;
        if (parameters.PeekTag().HasSameClassAndValue(Asn1Tag.ObjectIdentifier))
        {
            curve = parameters.ReadObjectIdentifier();
        }
        else
        {
            var domain = parameters.ReadSequence();
            domain.ReadIntegerBytes();
            var field = domain.ReadSequence();
            curve = field.ReadObjectIdentifier() == PrimeField ? Convert.ToHexString(Magnitude(field)) : "with a binary field";
        }

        return curve switch
        {
            "1.2.840.10045.3.1.7" or "FFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF" => SshKeyAlgorithm.EcdsaP256,
            "1.3.132.0.34"
                or "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFFFF0000000000000000FFFFFFFF" => SshKeyAlgorithm.EcdsaP384,
            "1.3.132.0.35" => SshKeyAlgorithm.EcdsaP521,
            ['0', '1', .. var rest] when rest.Length == 130 && rest.All(digit => digit == 'F') => SshKeyAlgorithm.EcdsaP521, // 2^521 - 1
            _ => throw new SshKeyException(SshKeyError.UnsupportedAlgorithm, $"EC curve {curve}"),
        };
    }

    private static HashAlgorithmName? Prf(string type) => type switch
    {
        "1.2.840.113549.2.7" => HashAlgorithmName.SHA1,
        "1.2.840.113549.2.8" => null,
        "1.2.840.113549.2.9" => HashAlgorithmName.SHA256,
        "1.2.840.113549.2.10" => HashAlgorithmName.SHA384,
        "1.2.840.113549.2.11" => HashAlgorithmName.SHA512,
        _ => throw new SshKeyException(SshKeyError.UnsupportedCipher, $"PBKDF2 PRF {type}"),
    };

    private static void Require(string type, string expected, string what)
    {
        if (type != expected)
        {
            throw new SshKeyException(SshKeyError.UnsupportedCipher, $"{what} {type}");
        }
    }

    /// <summary>BER is a superset of DER; old tools are not always strict.</summary>
    private static AsnReader Sequence(ReadOnlyMemory<byte> der) => new AsnReader(der, AsnEncodingRules.BER).ReadSequence();

    private static ReadOnlySpan<byte> Magnitude(AsnReader reader)
    {
        var number = reader.ReadIntegerBytes().Span;
        return number[0] < 0x80 ? KeyText.TrimZeros(number) : throw Malformed("negative INTEGER");
    }

    private static SshKeyException Malformed(string why) => new(SshKeyError.InvalidFormat, why);
}
