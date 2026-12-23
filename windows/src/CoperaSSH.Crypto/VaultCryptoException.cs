namespace CoperaSSH.Crypto;

/// <summary>Failures of the crypto core (docs/E2E.md §2).</summary>
public enum VaultCryptoError
{
    /// <summary>Wrong length, bad encoding or malformed value.</summary>
    InvalidInput,

    /// <summary>Sealed blob with a format byte other than <c>0x01</c>.</summary>
    UnsupportedFormat,

    /// <summary>AES-GCM tag check failed: wrong key, label or context, or tampered data.</summary>
    Authentication,

    /// <summary>Recovery key typo detected by its checksum.</summary>
    Checksum,

    /// <summary>Pairing or verification nonce does not match the commitment.</summary>
    Commitment,

    /// <summary>Item padding is malformed, or the item is too large.</summary>
    Padding,

    /// <summary>A vault grant from someone other than a pinned granter.</summary>
    UntrustedGranter,

    /// <summary>A grant or item older than what this device has already seen.</summary>
    StaleKeyVersion,
}

/// <summary>The only exception the crypto core throws for bad data. The message never contains key material.</summary>
public sealed class VaultCryptoException : Exception
{
    public VaultCryptoException(VaultCryptoError error, string? detail = null, Exception? innerException = null)
        : base(detail is null ? CodeOf(error) : $"{CodeOf(error)}: {detail}", innerException) => Error = error;

    public VaultCryptoError Error { get; }

    /// <summary>The error code shared with the spec and the vectors, e.g. <c>invalid-input</c>.</summary>
    public string Code => CodeOf(Error);

    internal static VaultCryptoException InvalidInput(string detail) => new(VaultCryptoError.InvalidInput, detail);

    private static string CodeOf(VaultCryptoError error) => error switch
    {
        VaultCryptoError.InvalidInput => "invalid-input",
        VaultCryptoError.UnsupportedFormat => "unsupported-format",
        VaultCryptoError.Authentication => "authentication",
        VaultCryptoError.Checksum => "checksum",
        VaultCryptoError.Commitment => "commitment",
        VaultCryptoError.Padding => "padding",
        VaultCryptoError.UntrustedGranter => "untrusted-granter",
        VaultCryptoError.StaleKeyVersion => "stale-key-version",
        _ => throw new ArgumentOutOfRangeException(nameof(error)),
    };
}
