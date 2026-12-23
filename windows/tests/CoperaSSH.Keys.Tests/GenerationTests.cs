namespace CoperaSSH.Keys.Tests;

public class GenerationTests
{
    public static TheoryData<SshKeyGenerationType> Types => [.. Enum.GetValues<SshKeyGenerationType>()];

    [KeygenTheory]
    [MemberData(nameof(Types))]
    public void A_generated_key_loads_in_ssh_keygen(SshKeyGenerationType type)
    {
        using var workspace = new Workspace();
        using var key = SshPrivateKey.Generate(type, "gen test");
        var text = key.ToOpenSshText();
        workspace.Write("key", text);
        Assert.Equal(key.FingerprintSha256, workspace.Fingerprint("key"));
        Assert.Equal(key.FingerprintMd5, workspace.Fingerprint("key", "md5"));
        Assert.Equal(key.AuthorizedKeysLine, workspace.RunKeygen("-y", "-f", "key").Trim());
        using var parsed = KeyAssert.Open(text);
        KeyAssert.Same(key, parsed);
    }

    [Theory]
    [MemberData(nameof(Types))]
    public void An_encrypted_export_opens_again(SshKeyGenerationType type)
    {
        using var key = SshPrivateKey.Generate(type);
        using var parsed = ParsedPrivateKey.Parse(OpenSshKeyFormat.Export(key, "pp", rounds: 1));
        Assert.True(parsed.IsEncrypted);
        Assert.Equal((key.Algorithm, key.FingerprintSha256), (parsed.Algorithm, parsed.FingerprintSha256));
        using var opened = parsed.Decrypt("pp");
        KeyAssert.Same(key, opened);
    }

    [Fact]
    public void Keys_are_unique_and_never_print_their_secret()
    {
        using var first = SshPrivateKey.Generate(SshKeyGenerationType.Ed25519);
        using var second = SshPrivateKey.Generate(SshKeyGenerationType.Ed25519);
        Assert.NotEqual(first.FingerprintSha256, second.FingerprintSha256);
        Assert.Matches("^SHA256:[A-Za-z0-9+/]{43}$", first.FingerprintSha256);
        Assert.Matches("^MD5(:[0-9a-f]{2}){16}$", first.FingerprintMd5);
        Assert.Equal(2, first.AuthorizedKeysLine.Split(' ').Length);
        Assert.Equal($"SshPrivateKey(ssh-ed25519, {first.FingerprintSha256})", first.ToString());
        Assert.Equal(first.FingerprintSha256, SshFingerprint.Sha256OfBase64(first.AuthorizedKeysLine.Split(' ')[1]));
        Assert.Null(SshFingerprint.Sha256OfBase64("not base64!"));
    }

    [Fact]
    public void A_decrypted_key_outlives_the_parsed_one()
    {
        using var key = SshPrivateKey.Generate(SshKeyGenerationType.EcdsaP256);
        var parsed = ParsedPrivateKey.Parse(key.ToOpenSshText());
        using var opened = parsed.Decrypt("ignored");
        parsed.Dispose();
        KeyAssert.Same(key, opened);
        key.Dispose();
        Assert.Throws<ObjectDisposedException>(() => key.ToOpenSshText());
    }
}
