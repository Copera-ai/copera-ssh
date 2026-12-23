using System.Formats.Asn1;
using System.Security.Cryptography;

namespace CoperaSSH.Keys;

public enum SshKeyError
{
    /// <summary>Not a private key we recognise, or a broken one (truncated, bad base64, bad DER).</summary>
    InvalidFormat,

    /// <summary>A key type the app does not support, such as <c>ssh-dss</c>.</summary>
    UnsupportedAlgorithm,

    /// <summary>A cipher or key derivation the app does not support.</summary>
    UnsupportedCipher,

    /// <summary>A PuTTY v3 key whose Argon2 parameters are outside what the app accepts.</summary>
    UnsupportedPuttyEncryption,

    /// <summary>The key is encrypted and no passphrase was given.</summary>
    PassphraseRequired,

    /// <summary>Decryption failed: a wrong passphrase, or a corrupt file.</summary>
    WrongPassphrase,

    /// <summary>The MAC of an unencrypted PuTTY file does not match: the file was modified.</summary>
    IntegrityCheckFailed,

    /// <summary>The key decodes but is inconsistent, such as a public part that does not match the private one.</summary>
    InvalidKey,

    /// <summary>The platform refused a cryptographic operation.</summary>
    CryptoFailure,
}

/// <summary>Every failure of this library. The message is fit for the user and never holds key material or a passphrase.</summary>
public sealed class SshKeyException : Exception
{
    internal SshKeyException(SshKeyError error, string detail = "", Exception? inner = null)
        : base(Describe(error, detail), inner) => Error = error;

    public SshKeyError Error { get; }

    /// <summary>Runs one public operation, turning the platform's exceptions into this one.</summary>
    internal static T Wrap<T>(Func<T> work)
    {
        try
        {
            return work();
        }
        catch (AsnContentException exception)
        {
            throw new SshKeyException(SshKeyError.InvalidFormat, "bad DER", exception);
        }
        catch (CryptographicException exception)
        {
            throw new SshKeyException(SshKeyError.CryptoFailure, exception.GetType().Name, exception);
        }
    }

    private static string Describe(SshKeyError error, string detail) => error switch
    {
        SshKeyError.InvalidFormat => $"Not a valid private key: {detail}",
        SshKeyError.UnsupportedAlgorithm => $"Unsupported key type {detail}",
        SshKeyError.UnsupportedCipher => $"Unsupported key encryption {detail}",
        SshKeyError.UnsupportedPuttyEncryption =>
            "Unsupported PuTTY key encryption. Convert the key to the OpenSSH format with PuTTYgen or remove its passphrase",
        SshKeyError.PassphraseRequired => "This key is protected by a passphrase",
        SshKeyError.WrongPassphrase => "Wrong passphrase",
        SshKeyError.IntegrityCheckFailed => "The key file is corrupt or was modified (integrity check failed)",
        SshKeyError.InvalidKey => $"Invalid key: {detail}",
        SshKeyError.CryptoFailure => $"Key operation failed: {detail}",
        _ => throw new ArgumentOutOfRangeException(nameof(error)),
    };
}
