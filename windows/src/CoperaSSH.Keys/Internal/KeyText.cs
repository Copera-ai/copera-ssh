using System.Buffers;
using System.Text;
using CoperaSSH.Crypto;

namespace CoperaSSH.Keys;

/// <summary>Small decoding helpers shared by the key formats.</summary>
internal static class KeyText
{
    /// <summary>Base64 with or without white space.</summary>
    internal static bool TryBase64(string text, out byte[] bytes)
    {
        var buffer = new byte[(text.Length / 4 * 3) + 3];
        var valid = Convert.TryFromBase64String(text, buffer, out var written);
        bytes = buffer[..written];
        System.Security.Cryptography.CryptographicOperations.ZeroMemory(buffer);
        return valid;
    }

    internal static bool TryHex(string text, out byte[] bytes)
    {
        bytes = new byte[text.Length / 2];
        return text.Length % 2 == 0 && Convert.FromHexString(text, bytes, out _, out _) == OperationStatus.Done;
    }

    /// <summary>A big-endian number without its leading zeros.</summary>
    internal static ReadOnlySpan<byte> TrimZeros(ReadOnlySpan<byte> number) => number.TrimStart((byte)0);

    /// <exception cref="SshKeyException"><see cref="SshKeyError.PassphraseRequired"/> when there is none.</exception>
    internal static SecretBytes Passphrase(string? passphrase) => string.IsNullOrEmpty(passphrase)
        ? throw new SshKeyException(SshKeyError.PassphraseRequired)
        : SecretBytes.Consume(Encoding.UTF8.GetBytes(passphrase));
}
