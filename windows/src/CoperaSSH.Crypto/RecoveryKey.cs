using System.Security.Cryptography;
using System.Text;

namespace CoperaSSH.Crypto;

/// <summary>
/// 240-bit recovery key <c>rk</c>: <c>30 bytes ‖ 20-bit checksum</c> = 52 Crockford base32 chars, shown as 13 groups of 4
/// joined by <c>-</c> (docs/E2E.md §4.2).
/// </summary>
public sealed class RecoveryKey : IDisposable
{
    public const int ByteCount = 30;
    public const int CharacterCount = 52;
    public const int GroupSize = 4;
    public const int GroupCount = CharacterCount / GroupSize;

    private const string Alphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
    private const int BitsPerCharacter = 5;
    private const int ChecksumBits = 20;

    private readonly SecretBytes _secret;

    public RecoveryKey(ReadOnlySpan<byte> bytes) =>
        _secret = new SecretBytes(Primitives.ExpectLength(bytes, ByteCount, "recovery key"));

    /// <summary><c>XXXX-XXXX-…</c> (13 groups of 4). Show it to the user once; never log it.</summary>
    public string Encoded
    {
        get
        {
            var text = new StringBuilder(CharacterCount + GroupCount - 1);
            var checksum = Checksum(_secret.Span);
            // 260 bits: the 240 of the key, then the checksum. Taken 5 at a time, most significant first.
            uint buffer = 0;
            var available = 0;
            var next = 0;
            for (var index = 0; index < CharacterCount; index++)
            {
                while (available < BitsPerCharacter)
                {
                    // The checksum is 2.5 bytes: its last nibble is followed by 4 bits that are never read.
                    var value = next < ByteCount ? _secret.Span[next] : (byte)(checksum << 4 >> (8 * (ByteCount + 2 - next)));
                    buffer = (buffer << 8) | value;
                    available += 8;
                    next++;
                }

                if (index > 0 && index % GroupSize == 0)
                {
                    text.Append('-');
                }

                available -= BitsPerCharacter;
                text.Append(Alphabet[(int)(buffer >> available) & 31]);
            }

            return text.ToString();
        }
    }

    internal ReadOnlySpan<byte> Bytes => _secret.Span;

    public static RecoveryKey Generate()
    {
        using var bytes = SecretBytes.Random(ByteCount);
        return new RecoveryKey(bytes.Span);
    }

    /// <summary>
    /// Parses user input (§4.2): ASCII only; uppercases; strips spaces, tabs, CR, LF and <c>-</c>; maps <c>O→0</c>,
    /// <c>I→1</c>, <c>L→1</c>. Wrong length or character is <c>invalid-input</c>, a bad checksum is <c>checksum</c>.
    /// </summary>
    public static RecoveryKey Parse(string input)
    {
        ArgumentNullException.ThrowIfNull(input);
        Span<byte> key = stackalloc byte[ByteCount + 1];
        try
        {
            uint buffer = 0;
            var available = 0;
            var characters = 0;
            var written = 0;
            foreach (var character in input)
            {
                if (character is ' ' or '\t' or '\r' or '\n' or '-')
                {
                    continue;
                }

                var value = ValueOf(character);
                if (++characters > CharacterCount)
                {
                    continue; // Keep scanning, so an invalid character is reported before the length, as in the Swift app.
                }

                buffer = (buffer << BitsPerCharacter) | (uint)value;
                available += BitsPerCharacter;
                if (available >= 8 && written < ByteCount)
                {
                    available -= 8;
                    key[written++] = (byte)(buffer >> available);
                }
            }

            if (characters != CharacterCount)
            {
                throw VaultCryptoException.InvalidInput("recovery key has the wrong length");
            }

            // The 20 bits left in the buffer are the checksum.
            if ((buffer & ((1u << ChecksumBits) - 1)) != Checksum(key[..ByteCount]))
            {
                throw new VaultCryptoException(VaultCryptoError.Checksum);
            }

            return new RecoveryKey(key[..ByteCount]);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(key);
        }
    }

    /// <summary><c>recoveryWrap = seal(recoveryKEK, "mk-recovery", userId, MK)</c> (61 bytes).</summary>
    public byte[] Wrap(AccountKey accountKey, ObjectId userId) => Wrap(accountKey, userId, testNonce: null);

    /// <summary>
    /// Opens <c>recoveryWrap</c>. <c>authentication</c> means "wrong recovery key". Run <see cref="AccountKey.Verify"/> on
    /// the result before storing it.
    /// </summary>
    public AccountKey Unwrap(ReadOnlySpan<byte> recoveryWrap, ObjectId userId)
    {
        using var kek = DeriveKek();
        using var bytes = Seal.Open(recoveryWrap, kek, SealLabel.MkRecovery, userId.ToByteArray());
        return new AccountKey(bytes.Span);
    }

    internal byte[] Wrap(AccountKey accountKey, ObjectId userId, byte[]? testNonce)
    {
        ArgumentNullException.ThrowIfNull(accountKey);
        using var kek = DeriveKek();
        return Seal.Protect(accountKey.Key, kek, SealLabel.MkRecovery, userId.ToByteArray(), testNonce);
    }

    /// <summary><c>recoveryKEK = HKDF(rk, "recovery-kek")</c>.</summary>
    internal SecretBytes DeriveKek() => Primitives.Hkdf(_secret, Primitives.Derivation.RecoveryKek);

    public void Dispose() => _secret.Dispose();

    public override string ToString() => "RecoveryKey(redacted)";

    private static int ValueOf(char character)
    {
        var upper = char.IsAscii(character) ? char.ToUpperInvariant(character) : '\0';
        var value = Alphabet.IndexOf(upper switch { 'O' => '0', 'I' or 'L' => '1', _ => upper }, StringComparison.Ordinal);
        return value >= 0 ? value : throw VaultCryptoException.InvalidInput("recovery key has invalid characters");
    }

    /// <summary>First 20 bits of <c>SHA-256(L("recovery-check") ‖ rk)</c>.</summary>
    private static uint Checksum(ReadOnlySpan<byte> key)
    {
        var copy = key.ToArray();
        var hash = Primitives.Hash(Primitives.HashDomain.RecoveryCheck, copy);
        CryptographicOperations.ZeroMemory(copy);
        return ((uint)hash[0] << 12) | ((uint)hash[1] << 4) | ((uint)hash[2] >> 4);
    }
}
