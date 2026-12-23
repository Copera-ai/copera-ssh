using CoperaSSH.Keys;

namespace CoperaSSH.Desktop;

/// <summary>What the user reads when a key does not work. Never holds key material or a passphrase.</summary>
public static class KeyErrorText
{
    public static string For(Exception exception) => exception is SshKeyException failure
        ? failure.Error switch
        {
            SshKeyError.InvalidFormat when failure.Message.Contains("public key", StringComparison.Ordinal) =>
                "This is a public key. Use the private key instead (the file without .pub).",
            SshKeyError.InvalidFormat =>
                "This does not look like a private key. Supported: OpenSSH, PEM (PKCS#1, SEC1, PKCS#8) and PuTTY .ppk.",
            SshKeyError.UnsupportedAlgorithm when failure.Message.Contains("ssh-dss", StringComparison.Ordinal) =>
                "DSA keys are no longer supported. Use an ED25519, ECDSA or RSA key.",
            SshKeyError.UnsupportedAlgorithm when failure.Message.Contains(" sk-", StringComparison.Ordinal) =>
                "Security-key (FIDO) keys are not supported yet.",
            SshKeyError.PassphraseRequired => "This key is protected by a passphrase. Enter it to continue.",
            SshKeyError.WrongPassphrase => "Wrong passphrase. Try again.",
            _ => failure.Message.TrimEnd('.') + ".",
        }
        : "The key could not be read or saved.";
}
