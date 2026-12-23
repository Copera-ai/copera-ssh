using System.Diagnostics.CodeAnalysis;
using System.Globalization;
using System.Security.Cryptography;
using CoperaSSH.Crypto;
using Org.BouncyCastle.Crypto.Generators;
using Org.BouncyCastle.Crypto.Parameters;

namespace CoperaSSH.Keys;

/// <param name="Type">An <see cref="Argon2Parameters"/> type.</param>
internal sealed record PpkArgon2(int Type, int MemoryKib, int Passes, int Lanes, byte[] Salt);

/// <summary>A parsed PuTTY file. <paramref name="PrivateBlob"/> is still encrypted, if it was.</summary>
internal sealed record PpkFile(
    int Version, SshKeyAlgorithm Algorithm, bool IsEncrypted, string Comment, byte[] PublicBlob, SecretBytes PrivateBlob, byte[] Mac,
    PpkArgon2? Argon2)
{
    internal string Encryption => IsEncrypted ? PpkKeyFormat.Aes : PpkKeyFormat.None;
}

/// <summary>
/// PuTTY private key files, versions 2 and 3 (PuTTY manual, appendix C). Both are AES-256-CBC with a MAC over the header
/// fields and the decrypted key. Version 2 derives its keys with SHA-1, version 3 with Argon2.
/// </summary>
internal static class PpkKeyFormat
{
    internal const string Aes = "aes256-cbc";
    internal const string None = "none";

    private const string Header = "PuTTY-User-Key-File-";
    private const int MaxLines = 4096;
    private const int AesKeyLength = 32;
    private const int IvLength = 16;
    private const int MacKeyLength = 32;

    // A hostile file must not exhaust the memory or hang the app.
    private const int MaxArgon2MemoryKib = 1 << 20;
    private const int MaxArgon2Lanes = 255;
    private const int MinArgon2SaltLength = 8;

    /// <summary>Memory in KiB times passes: some seconds of work, and far above what PuTTY chooses by itself.</summary>
    private const long MaxArgon2Cost = 1 << 22;

    internal static bool IsPpk(string text) => text.AsSpan().TrimStart().StartsWith(Header, StringComparison.Ordinal);

    internal static PpkFile Parse(string text)
    {
        var lines = new Queue<string>(text.Split(['\n', '\r'], StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries));

        // Fields come in a fixed order.
        string Field(string name) =>
            lines.TryDequeue(out var line) && line.Split(':', 2) is [var found, var value] && found == name
                ? value.Trim()
                : throw Malformed($"expected {name}");
        int Number(string name) =>
            int.TryParse(Field(name), NumberStyles.None, CultureInfo.InvariantCulture, out var number) ? number : throw Malformed($"bad {name}");
        byte[] Hex(string name) => KeyText.TryHex(Field(name), out var bytes) ? bytes : throw Malformed($"bad {name}");
        byte[] Base64(string name)
        {
            var count = Number(name);
            return count <= MaxLines && count <= lines.Count
                && KeyText.TryBase64(string.Concat(Enumerable.Range(0, count).Select(_ => lines.Dequeue())), out var bytes)
                    ? bytes
                    : throw Malformed($"bad {name}");
        }

        var version = lines.Peek().Split(':')[0][Header.Length..] switch
        {
            "2" => 2,
            "3" => 3,
            var other => throw Malformed($"file version {other} is not supported (only 2 and 3)"),
        };
        var algorithm = SshKeyAlgorithms.Parse(Field($"{Header}{version}"));
        var encryption = Field("Encryption");
        if (encryption is not (None or Aes))
        {
            throw new SshKeyException(SshKeyError.UnsupportedCipher, encryption);
        }

        var comment = Field("Comment");
        var publicBlob = Base64("Public-Lines");
        PpkArgon2? argon2 = null;
        if (version == 3 && encryption == Aes)
        {
            var type = Field("Key-Derivation") switch
            {
                "Argon2d" => Argon2Parameters.Argon2d,
                "Argon2i" => Argon2Parameters.Argon2i,
                "Argon2id" => Argon2Parameters.Argon2id,
                _ => throw new SshKeyException(SshKeyError.UnsupportedPuttyEncryption),
            };
            argon2 = new PpkArgon2(
                type, Number("Argon2-Memory"), Number("Argon2-Passes"), Number("Argon2-Parallelism"), Hex("Argon2-Salt"));
        }

        var privateBlob = SecretBytes.Consume(Base64("Private-Lines"));
        var mac = Hex("Private-MAC");
        return mac.Length == (version == 2 ? HMACSHA1.HashSizeInBytes : HMACSHA256.HashSizeInBytes)
            ? new PpkFile(version, algorithm, encryption == Aes, comment, publicBlob, privateBlob, mac, argon2)
            : throw Malformed("bad Private-MAC");
    }

    internal static SshPrivateKey Decrypt(PpkFile file, string? passphrase)
    {
        using var password = file.IsEncrypted ? KeyText.Passphrase(passphrase) : new SecretBytes([]);
        using var keys = file.Version == 2 ? DeriveV2(password.Span) : DeriveV3(file.Argon2, password.Span);
        using var plain = file.IsEncrypted
            ? KeyCipher.CbcDecrypt(
                BlockCipher.Aes, keys.Span[..AesKeyLength], keys.Span.Slice(AesKeyLength, IvLength), file.PrivateBlob.Span, pkcs7: false)
            : file.PrivateBlob;
        if (!CryptographicOperations.FixedTimeEquals(Mac(file, plain.Span, keys.Span[(AesKeyLength + IvLength)..]), file.Mac))
        {
            throw new SshKeyException(file.IsEncrypted ? SshKeyError.WrongPassphrase : SshKeyError.IntegrityCheckFailed);
        }

        return Decode(file, plain.Span);
    }

    /// <summary>
    /// Cipher key, zero IV and MAC key. The cipher key is the start of SHA-1(0 ‖ password) ‖ SHA-1(1 ‖ password), where the
    /// numbers are 32-bit words.
    /// </summary>
    [SuppressMessage("Security", "CA5350", Justification = "What PuTTY version 2 files use, needed to read them.")]
    private static SecretBytes DeriveV2(ReadOnlySpan<byte> password)
    {
        static void Hash(ReadOnlySpan<byte> prefix, ReadOnlySpan<byte> password, Span<byte> output)
        {
            using var sha1 = IncrementalHash.CreateHash(HashAlgorithmName.SHA1);
            sha1.AppendData(prefix);
            sha1.AppendData(password);
            sha1.GetHashAndReset(output);
        }

        var keys = new byte[AesKeyLength + IvLength + SHA1.HashSizeInBytes];
        Hash([0, 0, 0, 0], password, keys);
        Hash([0, 0, 0, 1], password, keys.AsSpan(SHA1.HashSizeInBytes));
        keys.AsSpan(AesKeyLength, IvLength).Clear();
        Hash("putty-private-key-file-mac-key"u8, password, keys.AsSpan(AesKeyLength + IvLength));
        return SecretBytes.Consume(keys);
    }

    /// <summary>Cipher key, IV and MAC key. The MAC key of an unencrypted file is empty.</summary>
    private static SecretBytes DeriveV3(PpkArgon2? argon2, ReadOnlySpan<byte> password)
    {
        if (argon2 is null)
        {
            return new SecretBytes(new byte[AesKeyLength + IvLength]);
        }

        if (argon2.Lanes is < 1 or > MaxArgon2Lanes || argon2.Passes < 1
            || argon2.MemoryKib < 8 * argon2.Lanes || argon2.MemoryKib > MaxArgon2MemoryKib
            || (long)argon2.MemoryKib * argon2.Passes > MaxArgon2Cost || argon2.Salt.Length < MinArgon2SaltLength)
        {
            throw new SshKeyException(SshKeyError.UnsupportedPuttyEncryption);
        }

        var generator = new Argon2BytesGenerator();
        generator.Init(new Argon2Parameters.Builder(argon2.Type)
            .WithVersion(Argon2Parameters.Version13)
            .WithMemoryAsKB(argon2.MemoryKib)
            .WithIterations(argon2.Passes)
            .WithParallelism(argon2.Lanes)
            .WithSalt(argon2.Salt)
            .Build());
        var secret = password.ToArray();
        var keys = new byte[AesKeyLength + IvLength + MacKeyLength];
        generator.GenerateBytes(secret, keys);
        CryptographicOperations.ZeroMemory(secret);
        return SecretBytes.Consume(keys);
    }

    [SuppressMessage("Security", "CA5350", Justification = "What PuTTY version 2 files use, needed to read them.")]
    private static byte[] Mac(PpkFile file, ReadOnlySpan<byte> privateBlob, ReadOnlySpan<byte> key)
    {
        using var input = new SshWireWriter();
        input.String(file.Algorithm.Name());
        input.String(file.Encryption);
        input.String(file.Comment);
        input.String(file.PublicBlob);
        input.String(privateBlob);
        return file.Version == 2 ? HMACSHA1.HashData(key, input.Written) : HMACSHA256.HashData(key, input.Written);
    }

    /// <summary>The private blob may end in padding, so what follows its fields is ignored.</summary>
    private static SshPrivateKey Decode(PpkFile file, ReadOnlySpan<byte> privateBlob)
    {
        var publicReader = new SshWireReader(file.PublicBlob);
        var privateReader = new SshWireReader(privateBlob);
        if (publicReader.Text() != file.Algorithm.Name())
        {
            throw new SshKeyException(SshKeyError.InvalidKey, "public key type does not match the header");
        }

        SshPrivateKey key;
        switch (file.Algorithm)
        {
            case SshKeyAlgorithm.Rsa:
                var e = publicReader.MPInt();
                var n = publicReader.MPInt();
                var d = privateReader.MPInt();
                var p = privateReader.MPInt();
                var q = privateReader.MPInt();
                key = SshPrivateKey.FromRsa(n, e, d, privateReader.MPInt(), p, q, file.Comment);
                break;
            case SshKeyAlgorithm.Ed25519:
                var publicKey = publicReader.String();
                using (var seed = Ed25519Seed(privateReader.String(), publicKey))
                {
                    key = SshPrivateKey.FromEd25519(seed.Span, publicKey, file.Comment);
                }

                break;
            default:
                if (publicReader.Text() != file.Algorithm.CurveName())
                {
                    throw new SshKeyException(SshKeyError.InvalidKey, "ECDSA curve mismatch");
                }

                key = SshPrivateKey.FromEcdsa(file.Algorithm, privateReader.MPInt(), publicReader.String(), file.Comment);
                break;
        }

        // Also refuses anything after the public key.
        if (!key.PublicKeyBlob.Span.SequenceEqual(file.PublicBlob))
        {
            key.Dispose();
            throw new SshKeyException(SshKeyError.InvalidKey, "public key does not match the private key");
        }

        return key;
    }

    /// <summary>
    /// PuTTY writes the seed as a 32-byte string, but its manual calls it an integer. So either byte order and missing zeros
    /// are accepted: the right form is the one that gives the public key.
    /// </summary>
    private static SecretBytes Ed25519Seed(ReadOnlySpan<byte> stored, ReadOnlySpan<byte> publicKey)
    {
        const int SeedLength = 32;
        var trimmed = KeyText.TrimZeros(stored);
        if (trimmed.Length <= SeedLength)
        {
            var seed = new byte[SeedLength];
            trimmed.CopyTo(seed.AsSpan(SeedLength - trimmed.Length));
            for (var attempt = 0; attempt < 2; attempt++)
            {
                if (publicKey.SequenceEqual(SshPrivateKey.Ed25519Public(seed)))
                {
                    return SecretBytes.Consume(seed);
                }

                seed.AsSpan().Reverse();
            }

            CryptographicOperations.ZeroMemory(seed);
        }

        throw new SshKeyException(SshKeyError.InvalidKey, "ed25519 private key does not match its public key");
    }

    private static SshKeyException Malformed(string why) => new(SshKeyError.InvalidFormat, $"PuTTY key: {why}");
}
