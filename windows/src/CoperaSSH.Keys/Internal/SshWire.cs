using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;
using CoperaSSH.Crypto;

namespace CoperaSSH.Keys;

/// <summary>
/// Reads the SSH wire encoding (RFC 4251 §5). Returned spans point into the source, so secrets are not copied.
/// </summary>
internal ref struct SshWireReader(ReadOnlySpan<byte> source)
{
    private static readonly UTF8Encoding StrictUtf8 = new(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true);

    /// <summary>What was not read yet.</summary>
    internal ReadOnlySpan<byte> Rest { get; private set; } = source;

    internal ReadOnlySpan<byte> Take(int count)
    {
        if (count > Rest.Length)
        {
            throw new SshKeyException(SshKeyError.InvalidFormat, "truncated data");
        }

        var taken = Rest[..count];
        Rest = Rest[count..];
        return taken;
    }

    internal uint UInt32() => BinaryPrimitives.ReadUInt32BigEndian(Take(sizeof(uint)));

    internal ReadOnlySpan<byte> String() => Take((int)Math.Min(UInt32(), int.MaxValue));

    internal string Text()
    {
        try
        {
            return StrictUtf8.GetString(String());
        }
        catch (DecoderFallbackException exception)
        {
            throw new SshKeyException(SshKeyError.InvalidFormat, "text field is not UTF-8", exception);
        }
    }

    /// <summary>Free text, such as a comment: bad UTF-8 is replaced instead of failing the import.</summary>
    internal string LenientText() => Encoding.UTF8.GetString(String());

    /// <summary>The magnitude of a non-negative integer, without leading zeros.</summary>
    internal ReadOnlySpan<byte> MPInt()
    {
        var number = String();
        return number is [>= 0x80, ..]
            ? throw new SshKeyException(SshKeyError.InvalidFormat, "negative mpint")
            : KeyText.TrimZeros(number);
    }
}

/// <summary>Writes the SSH wire encoding. The buffer may hold secrets, so it is zeroed when it grows and on dispose.</summary>
internal sealed class SshWireWriter : IDisposable
{
    private byte[] _buffer = new byte[256];

    internal int Length { get; private set; }

    internal ReadOnlySpan<byte> Written => _buffer.AsSpan(0, Length);

    internal void Raw(ReadOnlySpan<byte> bytes)
    {
        if (_buffer.Length - Length < bytes.Length)
        {
            var larger = new byte[Math.Max(_buffer.Length * 2, Length + bytes.Length)];
            Written.CopyTo(larger);
            CryptographicOperations.ZeroMemory(_buffer);
            _buffer = larger;
        }

        bytes.CopyTo(_buffer.AsSpan(Length));
        Length += bytes.Length;
    }

    internal void UInt32(uint value)
    {
        Span<byte> bytes = stackalloc byte[sizeof(uint)];
        BinaryPrimitives.WriteUInt32BigEndian(bytes, value);
        Raw(bytes);
    }

    internal void String(ReadOnlySpan<byte> bytes)
    {
        UInt32((uint)bytes.Length);
        Raw(bytes);
    }

    internal void String(string text) => String(Encoding.UTF8.GetBytes(text));

    /// <summary>A non-negative integer in its shortest form: a zero byte goes first when the top bit is set.</summary>
    internal void MPInt(ReadOnlySpan<byte> magnitude)
    {
        var trimmed = KeyText.TrimZeros(magnitude);
        var padded = trimmed is [>= 0x80, ..];
        UInt32((uint)trimmed.Length + (padded ? 1u : 0u));
        if (padded)
        {
            Raw([0]);
        }

        Raw(trimmed);
    }

    internal byte[] ToArray() => Written.ToArray();

    internal SecretBytes ToSecret() => new(Written);

    public void Dispose() => CryptographicOperations.ZeroMemory(_buffer);
}
