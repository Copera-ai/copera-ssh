using System.Buffers;
using SystemBase64Url = System.Buffers.Text.Base64Url;

namespace CoperaSSH.Crypto;

/// <summary>Canonical base64url without padding, the JSON encoding of every binary value (docs/E2E.md §2).</summary>
public static class Base64Url
{
    private static readonly SearchValues<char> Alphabet =
        SearchValues.Create("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_");

    public static string Encode(ReadOnlySpan<byte> bytes) => SystemBase64Url.EncodeToString(bytes);

    /// <summary>
    /// Strict: URL alphabet only, no <c>=</c>, unused trailing bits zero, so re-encoding reproduces the input.
    /// <c>null</c> otherwise.
    /// </summary>
    public static byte[]? Decode(string text)
    {
        ArgumentNullException.ThrowIfNull(text);
        if (text.Length % 4 == 1 || text.AsSpan().ContainsAnyExcept(Alphabet))
        {
            return null;
        }

        var bytes = new byte[SystemBase64Url.GetMaxDecodedLength(text.Length)];
        // Not TryDecodeFromChars: it throws, despite its name, when the unused trailing bits are not zero.
        return SystemBase64Url.DecodeFromChars(text, bytes, out _, out var written) == OperationStatus.Done
            && Encode(bytes.AsSpan(0, written)) == text
                ? bytes[..written]
                : null;
    }
}
