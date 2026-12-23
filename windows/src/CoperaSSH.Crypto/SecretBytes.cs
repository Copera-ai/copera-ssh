using System.Security.Cryptography;

namespace CoperaSSH.Crypto;

/// <summary>
/// Secret bytes in memory, zeroed on <see cref="Dispose"/>. The buffer is pinned, so the garbage collector never leaves a
/// moved copy behind. Never logged: <see cref="ToString"/> is redacted.
/// </summary>
/// <remarks>
/// There is no finalizer on purpose. One could zero the buffer while a span over it is still in use, and data sealed under
/// a zeroed key would be readable by anyone. Forgetting to dispose leaves the bytes in memory until the process ends.
/// </remarks>
public sealed class SecretBytes : IDisposable
{
    private readonly byte[] _bytes;
    private readonly Lock _gate = new();
    private bool _disposed;

    /// <summary>Copies <paramref name="bytes"/>. The caller zeroes its own copy.</summary>
    public SecretBytes(ReadOnlySpan<byte> bytes)
        : this(bytes.Length) => bytes.CopyTo(_bytes);

    private SecretBytes(int length) => _bytes = GC.AllocateArray<byte>(length, pinned: true);

    public int Length => _bytes.Length;

    /// <summary>The bytes. Valid until <see cref="Dispose"/>; do not dispose on one thread while another reads.</summary>
    public ReadOnlySpan<byte> Span
    {
        get
        {
            ObjectDisposedException.ThrowIf(_disposed, this);
            return _bytes;
        }
    }

    /// <summary>Moves <paramref name="bytes"/> in and zeroes the source.</summary>
    public static SecretBytes Consume(Span<byte> bytes)
    {
        var secret = new SecretBytes(bytes);
        CryptographicOperations.ZeroMemory(bytes);
        return secret;
    }

    /// <summary>Fresh bytes from the system CSPRNG.</summary>
    public static SecretBytes Random(int length)
    {
        var secret = new SecretBytes(length);
        RandomNumberGenerator.Fill(secret._bytes);
        return secret;
    }

    /// <summary>An independent copy, safe against a concurrent <see cref="Dispose"/>.</summary>
    public SecretBytes Copy()
    {
        lock (_gate)
        {
            return new SecretBytes(Span);
        }
    }

    /// <summary>Constant-time comparison (the length is not secret).</summary>
    public bool ContentEquals(SecretBytes other)
    {
        ArgumentNullException.ThrowIfNull(other);
        return CryptographicOperations.FixedTimeEquals(Span, other.Span);
    }

    public void Dispose()
    {
        lock (_gate)
        {
            _disposed = true;
            CryptographicOperations.ZeroMemory(_bytes);
        }
    }

    public override string ToString() => $"SecretBytes({Length} bytes, redacted)";
}
