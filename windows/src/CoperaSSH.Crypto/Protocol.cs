namespace CoperaSSH.Crypto;

/// <summary>
/// Constants of docs/E2E.md (spec v1). Every value here is a <b>protocol constant</b>, not branding: renaming the product
/// never changes them.
/// </summary>
public static class Protocol
{
    /// <summary>Domain-separation prefix of every HKDF info, AAD and hash input (<c>L(name)</c>, §2).</summary>
    public const string LabelPrefix = "termio/v1/";

    /// <summary>Name under which a key store keeps the device key and the MK. Frozen: changing it orphans existing installs.</summary>
    public const string KeyStoreName = "ai.copera.ssh.keys";

    /// <summary>Symmetric key size (MK, VK, derived keys).</summary>
    public const int KeySize = 32;

    /// <summary>AES-GCM nonce size.</summary>
    public const int GcmNonceSize = 12;

    /// <summary>AES-GCM tag size.</summary>
    public const int TagSize = 16;

    /// <summary>Pairing and verification nonces (<c>nD</c>, <c>nO</c>, <c>nI</c>).</summary>
    public const int ProtocolNonceSize = 32;

    /// <summary>SHA-256 digests: commitments and the owner proof hash.</summary>
    public const int HashSize = 32;

    /// <summary>Uncompressed SEC1 P-256 public key.</summary>
    public const int PublicKeySize = 65;

    /// <summary>Lowest valid <c>keyVersion</c> (§2).</summary>
    public const long MinKeyVersion = 1;

    /// <summary>Highest valid <c>keyVersion</c> (§2).</summary>
    public const long MaxKeyVersion = int.MaxValue;
}
