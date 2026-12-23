namespace CoperaSSH.Keys;

/// <summary>SSH key algorithms the app can parse and generate.</summary>
public enum SshKeyAlgorithm
{
    Ed25519,
    EcdsaP256,
    EcdsaP384,
    EcdsaP521,
    Rsa,
}

/// <summary>The container a private key was imported from.</summary>
public enum PrivateKeyFormat
{
    /// <summary><c>OPENSSH PRIVATE KEY</c> (openssh-key-v1).</summary>
    OpenSsh,

    /// <summary><c>RSA PRIVATE KEY</c>, possibly with the legacy <c>Proc-Type: 4,ENCRYPTED</c>.</summary>
    Pkcs1,

    /// <summary><c>EC PRIVATE KEY</c>, possibly with the legacy <c>Proc-Type: 4,ENCRYPTED</c>.</summary>
    Sec1,

    /// <summary><c>PRIVATE KEY</c> or <c>ENCRYPTED PRIVATE KEY</c>, PEM or DER.</summary>
    Pkcs8,

    /// <summary><c>PuTTY-User-Key-File-2</c>.</summary>
    Ppk2,

    /// <summary><c>PuTTY-User-Key-File-3</c>.</summary>
    Ppk3,
}

/// <summary>Key types the Generate tab offers.</summary>
public enum SshKeyGenerationType
{
    Ed25519,
    EcdsaP256,
    EcdsaP384,
    EcdsaP521,
    Rsa2048,
    Rsa4096,
}

public static class SshKeyAlgorithms
{
    /// <summary>The OpenSSH algorithm name, stored as <c>keyType</c> in the vault (docs/E2E.md §8.2).</summary>
    public static string Name(this SshKeyAlgorithm algorithm) => algorithm switch
    {
        SshKeyAlgorithm.Ed25519 => "ssh-ed25519",
        SshKeyAlgorithm.EcdsaP256 => "ecdsa-sha2-nistp256",
        SshKeyAlgorithm.EcdsaP384 => "ecdsa-sha2-nistp384",
        SshKeyAlgorithm.EcdsaP521 => "ecdsa-sha2-nistp521",
        SshKeyAlgorithm.Rsa => "ssh-rsa",
        _ => throw new ArgumentOutOfRangeException(nameof(algorithm)),
    };

    /// <exception cref="SshKeyException"><see cref="SshKeyError.UnsupportedAlgorithm"/>.</exception>
    public static SshKeyAlgorithm Parse(string name)
    {
        foreach (var algorithm in Enum.GetValues<SshKeyAlgorithm>())
        {
            if (algorithm.Name() == name)
            {
                return algorithm;
            }
        }

        throw new SshKeyException(SshKeyError.UnsupportedAlgorithm, name);
    }

    /// <summary><c>nistp256</c> and so on. ECDSA only.</summary>
    internal static string CurveName(this SshKeyAlgorithm algorithm) => algorithm.Name()["ecdsa-sha2-".Length..];
}
