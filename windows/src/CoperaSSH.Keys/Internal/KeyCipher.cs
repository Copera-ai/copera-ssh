using System.Buffers.Binary;
using System.Diagnostics.CodeAnalysis;
using System.Security.Cryptography;
using CoperaSSH.Crypto;
using Org.BouncyCastle.Crypto.Digests;
using Org.BouncyCastle.Crypto.Generators;
using Org.BouncyCastle.Crypto.Parameters;

namespace CoperaSSH.Keys;

/// <summary>A CBC cipher of a private key file.</summary>
internal enum BlockCipher
{
    Aes,
    TripleDes,
}

/// <summary>The symmetric primitives of private key files. Old ones are here to read files, never to write them.</summary>
internal static class KeyCipher
{
    private const int AesBlockSize = 16;
    private const int MaxPbkdf2Iterations = 10_000_000;

    /// <summary>AES in CTR mode with a big-endian counter (OpenSSH <c>aes*-ctr</c>); encrypts and decrypts.</summary>
    internal static SecretBytes AesCtr(ReadOnlySpan<byte> key, ReadOnlySpan<byte> iv, ReadOnlySpan<byte> data)
    {
        using var aes = Aes.Create();
        aes.SetKey(key);
        var output = new byte[(data.Length + AesBlockSize - 1) / AesBlockSize * AesBlockSize];
        var counter = BinaryPrimitives.ReadUInt128BigEndian(iv);
        for (var offset = 0; offset < output.Length; offset += AesBlockSize)
        {
            BinaryPrimitives.WriteUInt128BigEndian(output.AsSpan(offset), counter++);
        }

        aes.EncryptEcb(output, output, PaddingMode.None);
        for (var index = 0; index < data.Length; index++)
        {
            output[index] ^= data[index];
        }

        var result = new SecretBytes(output.AsSpan(0, data.Length));
        CryptographicOperations.ZeroMemory(output);
        return result;
    }

    internal static SecretBytes AesGcmOpen(ReadOnlySpan<byte> key, ReadOnlySpan<byte> iv, ReadOnlySpan<byte> data, ReadOnlySpan<byte> tag)
    {
        var plain = new byte[data.Length];
        try
        {
            using var aes = new AesGcm(key, tag.Length);
            aes.Decrypt(iv, data, tag, plain);
            return SecretBytes.Consume(plain);
        }
        catch (AuthenticationTagMismatchException exception)
        {
            throw new SshKeyException(SshKeyError.WrongPassphrase, inner: exception);
        }
    }

    /// <summary>CBC decryption. With <paramref name="pkcs7"/>, bad padding means the key was wrong.</summary>
    [SuppressMessage("Security", "CA5350", Justification = "3DES only reads old key files, which are then stored re-encrypted.")]
    internal static SecretBytes CbcDecrypt(BlockCipher cipher, ReadOnlySpan<byte> key, ReadOnlySpan<byte> iv, ReadOnlySpan<byte> data, bool pkcs7)
    {
        using SymmetricAlgorithm algorithm = cipher == BlockCipher.Aes ? Aes.Create() : TripleDES.Create();
        var blockSize = BlockSize(cipher);
        if (iv.Length != blockSize || data.IsEmpty || data.Length % blockSize != 0)
        {
            throw new SshKeyException(SshKeyError.InvalidFormat, "encrypted data is not block aligned");
        }

        algorithm.SetKey(key);
        var plain = new byte[data.Length];
        algorithm.DecryptCbc(data, iv, plain, PaddingMode.None);
        try
        {
            return new SecretBytes(pkcs7 ? WithoutPadding(plain, blockSize) : plain);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plain);
        }
    }

    internal static int BlockSize(BlockCipher cipher) => cipher == BlockCipher.Aes ? AesBlockSize : 8;

    /// <param name="hash">SHA-1, SHA-256, SHA-384 or SHA-512; <c>null</c> is SHA-224, which .NET does not have.</param>
    internal static SecretBytes Pbkdf2(
        SecretBytes password, ReadOnlySpan<byte> salt, int iterations, HashAlgorithmName? hash, int length)
    {
        if (iterations is < 1 or > MaxPbkdf2Iterations)
        {
            throw new SshKeyException(SshKeyError.UnsupportedCipher, "PBKDF2 iteration count");
        }

        if (hash is { } name)
        {
            return SecretBytes.Consume(Rfc2898DeriveBytes.Pbkdf2(password.Span, salt, iterations, name, length));
        }

        var secret = password.Span.ToArray();
        var generator = new Pkcs5S2ParametersGenerator(new Sha224Digest());
        generator.Init(secret, salt.ToArray(), iterations);
        var key = ((KeyParameter)generator.GenerateDerivedMacParameters(length * 8)).GetKey();
        CryptographicOperations.ZeroMemory(secret);
        return SecretBytes.Consume(key);
    }

    private static ReadOnlySpan<byte> WithoutPadding(ReadOnlySpan<byte> data, int blockSize)
    {
        int padding = data[^1];
        return padding >= 1 && padding <= blockSize && !data[^padding..].ContainsAnyExcept((byte)padding)
            ? data[..^padding]
            : throw new SshKeyException(SshKeyError.WrongPassphrase);
    }
}
