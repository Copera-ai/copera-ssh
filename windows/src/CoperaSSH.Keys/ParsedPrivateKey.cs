using System.Security.Cryptography;
using System.Text;

namespace CoperaSSH.Keys;

/// <summary>
/// A private key read from pasted text or a file, before decryption. The format is detected: OpenSSH, PEM (PKCS#1, SEC1,
/// PKCS#8, legacy encryption), PuTTY v2 and v3, and binary DER. An unencrypted key is decoded and validated here, so
/// <see cref="Decrypt"/> cannot fail for it.
/// </summary>
public sealed class ParsedPrivateKey : IDisposable
{
    private const char ByteOrderMark = '\uFEFF';

    private readonly SshPrivateKey? _decoded;
    private readonly Func<string?, SshPrivateKey>? _decrypt;

    private ParsedPrivateKey(PrivateKeyFormat format, SshPrivateKey decoded)
        : this(format, decoded.Algorithm, decoded.PublicKeyBlob, decoded.Comment) => _decoded = decoded;

    private ParsedPrivateKey(
        PrivateKeyFormat format, Func<string?, SshPrivateKey> decrypt, SshKeyAlgorithm? algorithm = null,
        ReadOnlyMemory<byte>? publicKeyBlob = null, string comment = "")
        : this(format, algorithm, publicKeyBlob, comment) => _decrypt = decrypt;

    private ParsedPrivateKey(PrivateKeyFormat format, SshKeyAlgorithm? algorithm, ReadOnlyMemory<byte>? publicKeyBlob, string comment)
    {
        Format = format;
        Algorithm = algorithm;
        PublicKeyBlob = publicKeyBlob;
        Comment = comment;
    }

    public PrivateKeyFormat Format { get; }

    /// <summary><c>null</c> while the container hides it (encrypted PKCS#8).</summary>
    public SshKeyAlgorithm? Algorithm { get; }

    /// <summary><c>null</c> while the container hides it (encrypted PEM).</summary>
    public ReadOnlyMemory<byte>? PublicKeyBlob { get; }

    public string? FingerprintSha256 => PublicKeyBlob is { } blob ? SshFingerprint.Sha256(blob.Span) : null;

    /// <summary>The comment of the file; empty for PEM and for an encrypted OpenSSH key, which hides it.</summary>
    public string Comment { get; }

    public bool IsEncrypted => _decrypt is not null;

    /// <summary>Parses pasted text.</summary>
    /// <exception cref="SshKeyException">The text is not a private key the app can use.</exception>
    public static ParsedPrivateKey Parse(string text)
    {
        ArgumentNullException.ThrowIfNull(text);
        return SshKeyException.Wrap(() => ParseText(text.TrimStart(ByteOrderMark)));
    }

    /// <summary>Parses the content of a file: one of the text formats, in UTF-8 or marked as UTF-16, or binary DER.</summary>
    /// <exception cref="SshKeyException">The file is not a private key the app can use.</exception>
    public static ParsedPrivateKey Parse(byte[] file)
    {
        ArgumentNullException.ThrowIfNull(file);
        return SshKeyException.Wrap(() =>
        {
            const byte DerSequence = 0x30;
            if (OpenSshKeyFormat.HasMagic(file))
            {
                return OpenSsh(file);
            }

            // A DER file can hold any bytes, but not a PEM block; a text file can start with the byte of a sequence, "0".
            return file is [DerSequence, ..] && file.AsSpan().IndexOf("-----BEGIN "u8) < 0
                ? ParseDer(file)
                : ParseText(Decode(file));
        });
    }

    /// <summary>The usable key, which the caller disposes. The passphrase is ignored when the key is not encrypted.</summary>
    /// <exception cref="SshKeyException">
    /// <see cref="SshKeyError.PassphraseRequired"/>, <see cref="SshKeyError.WrongPassphrase"/>, or a key that cannot be used.
    /// </exception>
    public SshPrivateKey Decrypt(string? passphrase) => SshKeyException.Wrap(() => _decrypt?.Invoke(passphrase) ?? _decoded!.Copy());

    /// <summary>
    /// As <see cref="Decrypt"/>, off the caller's thread. A file may ask for seconds of work; cancelling returns at once, and
    /// what is still computed is thrown away.
    /// </summary>
    /// <exception cref="SshKeyException">As <see cref="Decrypt"/>.</exception>
    public async Task<SshPrivateKey> DecryptAsync(string? passphrase, CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();
        var work = Task.Run(() => Decrypt(passphrase), CancellationToken.None);
        try
        {
            return await work.WaitAsync(cancellationToken);
        }
        catch (OperationCanceledException)
        {
            _ = work.ContinueWith(
                late => late.Result.Dispose(), CancellationToken.None, TaskContinuationOptions.OnlyOnRanToCompletion, TaskScheduler.Default);
            throw;
        }
    }

    public void Dispose() => _decoded?.Dispose();

    /// <summary>Windows editors save text with a byte order mark, and Notepad's "Unicode" is UTF-16.</summary>
    private static string Decode(ReadOnlySpan<byte> file)
    {
        foreach (var encoding in (Encoding[])[Encoding.UTF8, Encoding.Unicode, Encoding.BigEndianUnicode])
        {
            if (file.StartsWith(encoding.Preamble))
            {
                return encoding.GetString(file[encoding.Preamble.Length..]);
            }
        }

        return Encoding.UTF8.GetString(file);
    }

    private static ParsedPrivateKey ParseText(string text)
    {
        if (PpkKeyFormat.IsPpk(text))
        {
            return Ppk(PpkKeyFormat.Parse(text));
        }

        var blocks = PemBlock.ReadAll(text);
        try
        {
            // OpenSSL writes EC PARAMETERS before EC PRIVATE KEY.
            if (blocks.Find(block => block.Label != "EC PARAMETERS") is { } block)
            {
                return FromBlock(block);
            }

            throw LooksLikePublicKey(text) ? PublicKeyGiven() : new SshKeyException(SshKeyError.InvalidFormat, "no private key found");
        }
        finally
        {
            blocks.ForEach(block => CryptographicOperations.ZeroMemory(block.Body));
        }
    }

    private static ParsedPrivateKey FromBlock(PemBlock block)
    {
        switch (block.Label)
        {
            case OpenSshKeyFormat.Label:
                return OpenSsh(block.Body);
            case "RSA PRIVATE KEY":
                return Pem(PrivateKeyFormat.Pkcs1, block, SshKeyAlgorithm.Rsa);
            case "EC PRIVATE KEY":
                return Pem(PrivateKeyFormat.Sec1, block, algorithm: null);
            case "PRIVATE KEY":
                return new ParsedPrivateKey(PrivateKeyFormat.Pkcs8, PemKeyFormat.Decode(PrivateKeyFormat.Pkcs8, block.Body));
            case "ENCRYPTED PRIVATE KEY":
                return EncryptedPkcs8(block.Body);
            case "DSA PRIVATE KEY":
                throw new SshKeyException(SshKeyError.UnsupportedAlgorithm, "ssh-dss");
            case "PUBLIC KEY" or "RSA PUBLIC KEY" or "SSH2 PUBLIC KEY":
                throw PublicKeyGiven();
            default:
                throw new SshKeyException(SshKeyError.InvalidFormat, $"unsupported block {block.Label}");
        }
    }

    private static ParsedPrivateKey ParseDer(byte[] der) => PemKeyFormat.Detect(der) is { } format
        ? new ParsedPrivateKey(format, PemKeyFormat.Decode(format, der))
        : EncryptedPkcs8(der);

    private static ParsedPrivateKey OpenSsh(byte[] blob)
    {
        var container = OpenSshKeyFormat.Parse(blob);
        if (!container.IsEncrypted)
        {
            return new ParsedPrivateKey(PrivateKeyFormat.OpenSsh, OpenSshKeyFormat.Decrypt(container, null));
        }

        var algorithm = SshKeyAlgorithms.Parse(new SshWireReader(container.PublicBlob).Text());
        return new ParsedPrivateKey(
            PrivateKeyFormat.OpenSsh, passphrase => OpenSshKeyFormat.Decrypt(container, passphrase), algorithm, container.PublicBlob);
    }

    private static ParsedPrivateKey Pem(PrivateKeyFormat format, PemBlock block, SshKeyAlgorithm? algorithm)
    {
        if (block.Headers.GetValueOrDefault("Proc-Type")?.Contains("ENCRYPTED", StringComparison.OrdinalIgnoreCase) != true)
        {
            return new ParsedPrivateKey(format, PemKeyFormat.Decode(format, block.Body));
        }

        var encrypted = PemKeyFormat.ReadLegacy(format, block);
        return new ParsedPrivateKey(format, passphrase => PemKeyFormat.DecryptLegacy(encrypted, passphrase), algorithm);
    }

    private static ParsedPrivateKey EncryptedPkcs8(byte[] der)
    {
        var encrypted = PemKeyFormat.ReadEncryptedPkcs8(der);
        return new ParsedPrivateKey(PrivateKeyFormat.Pkcs8, passphrase => PemKeyFormat.DecryptPkcs8(encrypted, passphrase));
    }

    private static ParsedPrivateKey Ppk(PpkFile file)
    {
        var format = file.Version == 2 ? PrivateKeyFormat.Ppk2 : PrivateKeyFormat.Ppk3;
        return file.IsEncrypted
            ? new ParsedPrivateKey(format, passphrase => PpkKeyFormat.Decrypt(file, passphrase), file.Algorithm, file.PublicBlob, file.Comment)
            : new ParsedPrivateKey(format, PpkKeyFormat.Decrypt(file, null));
    }

    private static bool LooksLikePublicKey(string text)
    {
        var trimmed = text.TrimStart();
        return trimmed.StartsWith("---- BEGIN SSH2 PUBLIC KEY", StringComparison.Ordinal)
            || Enum.GetValues<SshKeyAlgorithm>().Any(algorithm => trimmed.StartsWith(algorithm.Name() + " ", StringComparison.Ordinal));
    }

    private static SshKeyException PublicKeyGiven() => new(SshKeyError.InvalidFormat, "this is a public key; the private key is needed");
}
