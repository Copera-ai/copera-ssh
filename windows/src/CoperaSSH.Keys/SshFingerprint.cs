using System.Diagnostics.CodeAnalysis;
using System.Security.Cryptography;

namespace CoperaSSH.Keys;

/// <summary>Fingerprints of an SSH public key blob, written as <c>ssh-keygen -l</c> prints them.</summary>
public static class SshFingerprint
{
    /// <summary><c>SHA256:</c> and unpadded base64.</summary>
    public static string Sha256(ReadOnlySpan<byte> publicKeyBlob) =>
        "SHA256:" + Convert.ToBase64String(SHA256.HashData(publicKeyBlob)).TrimEnd('=');

    /// <summary><c>MD5:aa:bb:…</c>, for comparing with old tools only.</summary>
    [SuppressMessage("Security", "CA5351", Justification = "Displays the legacy fingerprint format; nothing trusts it.")]
    public static string Md5(ReadOnlySpan<byte> publicKeyBlob) =>
        "MD5:" + string.Join(':', MD5.HashData(publicKeyBlob).Select(value => value.ToString("x2", null)));

    /// <summary>For the key field of a <c>known_hosts</c> line; <c>null</c> when it is not base64.</summary>
    public static string? Sha256OfBase64(string key) => KeyText.TryBase64(key, out var blob) ? Sha256(blob) : null;
}
