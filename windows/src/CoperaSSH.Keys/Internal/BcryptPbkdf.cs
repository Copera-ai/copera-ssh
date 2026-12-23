using System.Buffers.Binary;
using System.Numerics;
using System.Security.Cryptography;
using CoperaSSH.Crypto;

namespace CoperaSSH.Keys;

/// <summary>
/// OpenBSD <c>bcrypt_pbkdf</c>, the key derivation of encrypted OpenSSH keys. Written here because neither .NET nor
/// BouncyCastle has it: BouncyCastle's bcrypt only offers the password-hash form.
/// </summary>
internal static class BcryptPbkdf
{
    /// <summary>A hostile file must not hang the app.</summary>
    internal const int MaxRounds = 50_000;

    private const int HashSize = 32;
    private const int Sha512Size = 64;

    private static ReadOnlySpan<byte> Magic => "OxychromaticBlowfishSwatDynamite"u8;

    internal static SecretBytes Derive(ReadOnlySpan<byte> password, ReadOnlySpan<byte> salt, int rounds, int length)
    {
        if (rounds is < 1 or > MaxRounds)
        {
            throw new SshKeyException(SshKeyError.UnsupportedCipher, $"bcrypt rounds {rounds}");
        }

        if (password.IsEmpty || salt.IsEmpty || length is < 1 or > HashSize * HashSize)
        {
            throw new SshKeyException(SshKeyError.InvalidFormat, "bad bcrypt parameters");
        }

        Span<byte> hashedPassword = stackalloc byte[Sha512Size];
        Span<byte> hashedSalt = stackalloc byte[Sha512Size];
        Span<byte> block = stackalloc byte[HashSize];
        Span<byte> output = stackalloc byte[HashSize];
        SHA512.HashData(password, hashedPassword);
        var key = new byte[length];
        var numberedSalt = new byte[salt.Length + sizeof(uint)];
        salt.CopyTo(numberedSalt);

        // The output bytes of each block are spread over the whole key, one every "stride" bytes.
        var stride = (length + HashSize - 1) / HashSize;
        for (var start = 0; start < stride; start++)
        {
            BinaryPrimitives.WriteInt32BigEndian(numberedSalt.AsSpan(salt.Length), start + 1);
            SHA512.HashData(numberedSalt, hashedSalt);
            Hash(hashedPassword, hashedSalt, block);
            block.CopyTo(output);
            for (var round = 1; round < rounds; round++)
            {
                SHA512.HashData(block, hashedSalt);
                Hash(hashedPassword, hashedSalt, block);
                for (var index = 0; index < HashSize; index++)
                {
                    output[index] ^= block[index];
                }
            }

            for (int index = 0, target = start; target < length; index++, target += stride)
            {
                key[target] = output[index];
            }
        }

        CryptographicOperations.ZeroMemory(hashedPassword);
        CryptographicOperations.ZeroMemory(block);
        CryptographicOperations.ZeroMemory(output);
        return SecretBytes.Consume(key);
    }

    /// <summary>Encrypts the magic text 64 times under a schedule of 64 rounds. The output words are little-endian.</summary>
    private static void Hash(ReadOnlySpan<byte> password, ReadOnlySpan<byte> salt, Span<byte> output)
    {
        using var cipher = new Blowfish();
        cipher.Expand(password, salt);
        for (var round = 0; round < 64; round++)
        {
            cipher.Expand(salt);
            cipher.Expand(password);
        }

        for (var offset = 0; offset < HashSize; offset += 2 * sizeof(uint))
        {
            var left = BinaryPrimitives.ReadUInt32BigEndian(Magic[offset..]);
            var right = BinaryPrimitives.ReadUInt32BigEndian(Magic[(offset + sizeof(uint))..]);
            for (var round = 0; round < 64; round++)
            {
                cipher.Encrypt(ref left, ref right);
            }

            BinaryPrimitives.WriteUInt32LittleEndian(output[offset..], left);
            BinaryPrimitives.WriteUInt32LittleEndian(output[(offset + sizeof(uint))..], right);
        }
    }
}

/// <summary>The Blowfish block cipher with the salted key schedule bcrypt needs.</summary>
internal sealed class Blowfish : IDisposable
{
    private const int BoxSize = 256;

    /// <summary>P, then the four S-boxes.</summary>
    private readonly uint[] _state = BlowfishTables.InitialState.ToArray();

    /// <summary>
    /// Mixes the key into P, then replaces the whole state with a chain of encryptions, mixing in the salt if there is one.
    /// </summary>
    internal void Expand(ReadOnlySpan<byte> key, ReadOnlySpan<byte> salt = default)
    {
        var cursor = 0;
        for (var index = 0; index < BlowfishTables.PLength; index++)
        {
            _state[index] ^= NextWord(key, ref cursor);
        }

        cursor = 0;
        uint left = 0, right = 0;
        for (var index = 0; index < _state.Length; index += 2)
        {
            if (!salt.IsEmpty)
            {
                left ^= NextWord(salt, ref cursor);
                right ^= NextWord(salt, ref cursor);
            }

            Encrypt(ref left, ref right);
            _state[index] = left;
            _state[index + 1] = right;
        }
    }

    internal void Encrypt(ref uint left, ref uint right)
    {
        ReadOnlySpan<uint> p = _state.AsSpan(0, BlowfishTables.PLength);
        var boxes = _state.AsSpan(BlowfishTables.PLength);
        ReadOnlySpan<uint> s0 = boxes[..BoxSize], s1 = boxes.Slice(BoxSize, BoxSize);
        ReadOnlySpan<uint> s2 = boxes.Slice(2 * BoxSize, BoxSize), s3 = boxes.Slice(3 * BoxSize, BoxSize);
        uint a = left ^ p[0], b = right;
        for (var round = 1; round < BlowfishTables.PLength - 1; round += 2)
        {
            b ^= (((s0[(byte)(a >> 24)] + s1[(byte)(a >> 16)]) ^ s2[(byte)(a >> 8)]) + s3[(byte)a]) ^ p[round];
            a ^= (((s0[(byte)(b >> 24)] + s1[(byte)(b >> 16)]) ^ s2[(byte)(b >> 8)]) + s3[(byte)b]) ^ p[round + 1];
        }

        left = b ^ p[^1];
        right = a;
    }

    public void Dispose() => Array.Clear(_state);

    /// <summary>The next big-endian word of the data, read as an endless loop.</summary>
    private static uint NextWord(ReadOnlySpan<byte> data, ref int cursor)
    {
        uint word = 0;
        for (var index = 0; index < sizeof(uint); index++)
        {
            word = BitOperations.RotateLeft(word, 8) | data[cursor];
            cursor = (cursor + 1) % data.Length;
        }

        return word;
    }
}
