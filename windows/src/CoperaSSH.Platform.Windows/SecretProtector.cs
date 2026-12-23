using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Text;

namespace CoperaSSH.Platform.Windows;

/// <summary>Encrypts what goes to disk.</summary>
internal interface ISecretProtector
{
    /// <param name="secret">What to protect.</param>
    /// <param name="purpose">Must be the same to open it, so one file cannot take the place of another.</param>
    byte[] Protect(ReadOnlySpan<byte> secret, string purpose);

    /// <exception cref="CryptographicException">Not protected here, for this purpose, or damaged.</exception>
    byte[] Unprotect(ReadOnlySpan<byte> box, string purpose);
}

/// <summary>DPAPI for the current user: only this Windows account on this PC opens it.</summary>
[SupportedOSPlatform("windows")]
internal sealed class DpapiProtector : ISecretProtector
{
    public byte[] Protect(ReadOnlySpan<byte> secret, string purpose)
    {
        var copy = secret.ToArray();
        try
        {
            return ProtectedData.Protect(copy, Encoding.UTF8.GetBytes(purpose), DataProtectionScope.CurrentUser);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(copy);
        }
    }

    public byte[] Unprotect(ReadOnlySpan<byte> box, string purpose) =>
        ProtectedData.Unprotect(box.ToArray(), Encoding.UTF8.GetBytes(purpose), DataProtectionScope.CurrentUser);
}
