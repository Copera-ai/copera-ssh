using System.Security.Cryptography;
using System.Text;

namespace CoperaSSH.Keys.Tests;

/// <summary>Broken input gives an <see cref="SshKeyException"/>, never another exception.</summary>
public class RobustnessTests
{
    [Fact]
    public void Truncated_text()
    {
        foreach (var sample in Samples())
        {
            for (var length = 0; length < sample.Length; length += 7)
            {
                Attempt(() => ParsedPrivateKey.Parse(sample[..length]));
            }
        }
    }

    [Fact]
    public void Corrupted_and_truncated_containers()
    {
        foreach (var body in Samples().SelectMany(PemBlock.ReadAll).Select(block => block.Body).Concat(DerSamples()))
        {
            for (var index = 0; index < body.Length; index += 3)
            {
                var corrupted = body.ToArray();
                corrupted[index] ^= (byte)RandomNumberGenerator.GetInt32(1, 256);
                Attempt(() => ParsedPrivateKey.Parse(corrupted));
                Attempt(() => ParsedPrivateKey.Parse(body[..index]));
            }
        }
    }

    [Fact]
    public void Corrupted_and_missing_putty_lines()
    {
        foreach (var sample in Samples().Where(PpkKeyFormat.IsPpk))
        {
            var lines = sample.Split('\n');
            for (var index = 0; index < lines.Length; index++)
            {
                string[] before = lines[..index], after = lines[(index + 1)..];
                Attempt(() => ParsedPrivateKey.Parse(string.Join('\n', [.. before, new string([.. lines[index].Reverse()]), .. after])));
                Attempt(() => ParsedPrivateKey.Parse(string.Join('\n', [.. before, .. after])));
            }
        }
    }

    [Fact]
    public void Random_bytes()
    {
        foreach (var length in new[] { 0, 1, 2, 15, 64, 300, 2000 })
        {
            for (var round = 0; round < 20; round++)
            {
                var bytes = RandomNumberGenerator.GetBytes(length);
                Attempt(() => ParsedPrivateKey.Parse(bytes));
                Attempt(() => ParsedPrivateKey.Parse([0x30, 0x82, .. bytes]));
                Attempt(() => ParsedPrivateKey.Parse([.. OpenSshKeyFormat.Magic, .. bytes]));
            }
        }
    }

    [Theory]
    [InlineData("", "no private key found")]
    [InlineData("hello world", "no private key found")]
    [InlineData("0123", "no private key found")]
    [InlineData("-----BEGIN -----", "missing -----END ----- line")]
    [InlineData("-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n", "missing -----END OPENSSH PRIVATE KEY----- line")]
    [InlineData(
        "-----BEGIN OPENSSH PRIVATE KEY-----\n!!!!\n-----END OPENSSH PRIVATE KEY-----\n", "bad base64 in OPENSSH PRIVATE KEY block")]
    [InlineData("-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n", "unsupported block CERTIFICATE")]
    [InlineData("-----BEGIN PUBLIC KEY-----\nAAAA\n-----END PUBLIC KEY-----\n", "the private key is needed")]
    [InlineData("  ssh-ed25519 AAAA comment", "the private key is needed")]
    public void Common_mistakes_have_a_clear_message(string text, string message) =>
        KeyAssert.Fails(SshKeyError.InvalidFormat, message, () => ParsedPrivateKey.Parse(text));

    [Fact]
    public void Windows_line_endings_and_text_around_the_key_are_accepted()
    {
        using var key = SshPrivateKey.Generate(SshKeyGenerationType.EcdsaP256, "crlf");
        foreach (var text in new[] { "Here it is:\n\n  " + key.ToOpenSshText() + "\nbye", new PpkBuilder(3).Build(key) })
        {
            using var opened = KeyAssert.Open(text.ReplaceLineEndings("\r\n"));
            KeyAssert.Same(key, opened);
        }
    }

    [Fact]
    public void Text_files_with_a_byte_order_mark_are_accepted()
    {
        using var key = SshPrivateKey.Generate(SshKeyGenerationType.Ed25519, "bom");
        foreach (var text in new[] { key.ToOpenSshText(), new PpkBuilder(3).Build(key) })
        {
            foreach (var encoding in new[] { Encoding.UTF8, Encoding.Unicode, Encoding.BigEndianUnicode })
            {
                using var parsed = ParsedPrivateKey.Parse([.. encoding.GetPreamble(), .. encoding.GetBytes(text)]);
                using var opened = parsed.Decrypt(null);
                KeyAssert.Same(key, opened);
            }

            using var pasted = KeyAssert.Open("\uFEFF" + text);
            KeyAssert.Same(key, pasted);
        }
    }

    [Fact]
    public async Task Decrypting_in_the_background_can_be_cancelled()
    {
        using var key = SshPrivateKey.Generate(SshKeyGenerationType.Ed25519, "async");
        using var parsed = ParsedPrivateKey.Parse(new PpkBuilder(3, "pp").Build(key));
        using var opened = await parsed.DecryptAsync("pp");
        KeyAssert.Same(key, opened);
        var wrong = await Assert.ThrowsAsync<SshKeyException>(() => parsed.DecryptAsync("wrong"));
        Assert.Equal(SshKeyError.WrongPassphrase, wrong.Error);
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => parsed.DecryptAsync("pp", new CancellationToken(canceled: true)));

        // Some seconds of work, which the caller does not wait for.
        using var slow = ParsedPrivateKey.Parse(new PpkBuilder(3, "pp").Build(key)
            .Replace("Argon2-Memory: 64", "Argon2-Memory: 262144", StringComparison.Ordinal)
            .Replace("Argon2-Passes: 2", "Argon2-Passes: 8", StringComparison.Ordinal));
        using var stop = new CancellationTokenSource();
        var work = slow.DecryptAsync("pp", stop.Token);
        await stop.CancelAsync();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => work);
    }

    private static void Attempt(Func<ParsedPrivateKey> parse)
    {
        try
        {
            using var parsed = parse();
            using var key = parsed.Decrypt("pp");
        }
        catch (SshKeyException exception)
        {
            Assert.NotEmpty(exception.Message);
        }
    }

    private static List<string> Samples()
    {
        using var ed25519 = SshPrivateKey.Generate(SshKeyGenerationType.Ed25519, "r");
        using var ecdsa = SshPrivateKey.Generate(SshKeyGenerationType.EcdsaP384, "r");
        using var rsa = SshPrivateKey.Generate(SshKeyGenerationType.Rsa2048, "r");
        return
        [
            ed25519.ToOpenSshText(), OpenSshKeyFormat.Export(ecdsa, "pp", rounds: 1), rsa.ToOpenSshText(),
            new PpkBuilder(2, "pp").Build(rsa), new PpkBuilder(3).Build(ecdsa), new PpkBuilder(3, "pp").Build(ed25519),
        ];
    }

    private static List<byte[]> DerSamples()
    {
        using var rsa = RSA.Create(2048);
        using var ecdsa = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var encryption = new PbeParameters(PbeEncryptionAlgorithm.Aes256Cbc, HashAlgorithmName.SHA256, 10);
        return
        [
            rsa.ExportRSAPrivateKey(), rsa.ExportPkcs8PrivateKey(), ecdsa.ExportECPrivateKey(), ecdsa.ExportPkcs8PrivateKey(),
            ecdsa.ExportEncryptedPkcs8PrivateKey("pp", encryption),
        ];
    }
}
