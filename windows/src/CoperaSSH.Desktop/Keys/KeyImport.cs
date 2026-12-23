using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Keys;

namespace CoperaSSH.Desktop;

/// <summary>The vault fields that come from one private key.</summary>
public sealed record KeyMaterial(string KeyType, string PrivateKey, string PublicKey)
{
    public override string ToString() => $"KeyMaterial({KeyType}, redacted)";
}

/// <summary>
/// What happens between a key the user gives and the item in the vault, which always holds OpenSSH text (docs/E2E.md §8.2).
/// Decrypting and encrypting are slow on purpose: call these off the UI thread.
/// </summary>
public static class KeyImport
{
    /// <summary>A bigger file is not a private key.</summary>
    public const int MaxFileSize = 256 * 1024;

    private static readonly HashSet<string> KeyExtensions =
        new([".pem", ".key", ".ppk", ".der", ".openssh", ".priv", ".txt"], StringComparer.OrdinalIgnoreCase);

    /// <summary>Converts a parsed key. One that had a passphrase keeps it.</summary>
    public static KeyMaterial Convert(ParsedPrivateKey parsed, string? passphrase)
    {
        ArgumentNullException.ThrowIfNull(parsed);
        using var key = parsed.Decrypt(passphrase);
        return Material(key, parsed.IsEncrypted ? passphrase : null);
    }

    public static KeyMaterial Generate(SshKeyGenerationType type, string comment, string? passphrase)
    {
        using var key = SshPrivateKey.Generate(type, comment);
        return Material(key, passphrase);
    }

    public static KeyItem ToItem(KeyMaterial material, string label, ObjectId vaultId, string? savedPassphrase)
    {
        ArgumentNullException.ThrowIfNull(material);
        return new KeyItem
        {
            VaultId = vaultId,
            Label = label.NonBlank() ?? "Key",
            KeyType = material.KeyType,
            PrivateKey = material.PrivateKey,
            PublicKey = material.PublicKey,
            Passphrase = string.IsNullOrEmpty(savedPassphrase) ? null : savedPassphrase,
        };
    }

    /// <summary><c>deploy.pem</c> → <c>deploy</c>; <c>id_ed25519</c> stays.</summary>
    public static string LabelFor(string fileName) =>
        (KeyExtensions.Contains(Path.GetExtension(fileName)) ? Path.GetFileNameWithoutExtension(fileName) : Path.GetFileName(fileName)).Trim();

    /// <summary>Whether a stored key has a passphrase; <c>null</c> when the vault does not hold a readable private key.</summary>
    public static bool? IsEncrypted(KeyItem item)
    {
        ArgumentNullException.ThrowIfNull(item);
        if (item.PrivateKey.Length == 0)
        {
            return null;
        }

        try
        {
            using var parsed = ParsedPrivateKey.Parse(item.PrivateKey);
            return parsed.IsEncrypted;
        }
        catch (SshKeyException)
        {
            return null;
        }
    }

    /// <summary>Checks a passphrase against a stored key.</summary>
    /// <exception cref="SshKeyException">It does not open the key.</exception>
    public static void Verify(KeyItem item, string? passphrase)
    {
        ArgumentNullException.ThrowIfNull(item);
        using var parsed = ParsedPrivateKey.Parse(item.PrivateKey);
        using var key = parsed.Decrypt(passphrase);
    }

    /// <summary>Encrypts a stored key again. Without a new passphrase the key is left without one.</summary>
    /// <exception cref="SshKeyException">The current passphrase does not open the key.</exception>
    public static KeyItem ChangePassphrase(KeyItem item, string? current, string? replacement, bool save)
    {
        ArgumentNullException.ThrowIfNull(item);
        using var parsed = ParsedPrivateKey.Parse(item.PrivateKey);
        using var key = parsed.Decrypt(current);
        var material = Material(key, replacement);
        return item with
        {
            KeyType = material.KeyType,
            PrivateKey = material.PrivateKey,
            PublicKey = material.PublicKey,
            Passphrase = save && !string.IsNullOrEmpty(replacement) ? replacement : null,
        };
    }

    /// <summary>Of an <c>authorized_keys</c> line: type, base64 and an optional comment.</summary>
    public static string? Fingerprint(string publicKeyLine)
    {
        ArgumentNullException.ThrowIfNull(publicKeyLine);
        return publicKeyLine.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries) is [_, var blob, ..]
            ? SshFingerprint.Sha256OfBase64(blob)
            : null;
    }

    /// <summary>A file name for Export, safe on any system.</summary>
    public static string PublicKeyFileName(string label)
    {
        ArgumentNullException.ThrowIfNull(label);
        var safe = string.Concat(label.Select(character => char.IsLetterOrDigit(character) || character is '-' or '_' or '.' ? character : '_'));
        return safe.Trim('.', '_') is { Length: > 0 } name ? name + ".pub" : "key.pub";
    }

    private static KeyMaterial Material(SshPrivateKey key, string? passphrase) =>
        new(key.Algorithm.Name(), key.ToOpenSshText(string.IsNullOrEmpty(passphrase) ? null : passphrase), key.AuthorizedKeysLine);
}
