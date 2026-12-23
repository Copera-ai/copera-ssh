namespace CoperaSSH.Keys.Tests;

/// <summary>Cross-checks with the installed <c>ssh-keygen</c>.</summary>
public class OpenSshFormatTests
{
    public static TheoryData<string, int, SshKeyAlgorithm> Kinds => new()
    {
        { "ed25519", 256, SshKeyAlgorithm.Ed25519 },
        { "ecdsa", 256, SshKeyAlgorithm.EcdsaP256 },
        { "ecdsa", 384, SshKeyAlgorithm.EcdsaP384 },
        { "ecdsa", 521, SshKeyAlgorithm.EcdsaP521 },
        { "rsa", 2048, SshKeyAlgorithm.Rsa },
    };

    [KeygenTheory]
    [MemberData(nameof(Kinds))]
    public void Reads_an_unencrypted_key(string type, int bits, SshKeyAlgorithm algorithm)
    {
        using var workspace = new Workspace();
        using var parsed = ParsedPrivateKey.Parse(workspace.NewKey(type, bits));
        Assert.Equal((PrivateKeyFormat.OpenSsh, false, algorithm), (parsed.Format, parsed.IsEncrypted, parsed.Algorithm!.Value));
        using var key = parsed.Decrypt(null);
        Assert.Equal(workspace.ReadText("id.pub").Trim(), key.AuthorizedKeysLine);
        Assert.Equal(workspace.Fingerprint("id"), parsed.FingerprintSha256);
        Assert.Equal(Workspace.WithoutComment(key.AuthorizedKeysLine), workspace.PublicKeyOf(key.ToOpenSshText()));
    }

    [KeygenTheory]
    [InlineData("aes256-ctr")]
    [InlineData("aes128-ctr")]
    [InlineData("aes192-ctr")]
    [InlineData("aes128-cbc")]
    [InlineData("aes192-cbc")]
    [InlineData("aes256-cbc")]
    [InlineData("aes128-gcm@openssh.com")]
    [InlineData("aes256-gcm@openssh.com")]
    public void Decrypts_every_cipher(string cipher)
    {
        using var workspace = new Workspace();
        using var parsed = ParsedPrivateKey.Parse(workspace.NewKey("ecdsa", 384, Workspace.Passphrase, "-a", "2", "-Z", cipher));
        Assert.True(parsed.IsEncrypted);
        Assert.Equal(workspace.Fingerprint("id"), parsed.FingerprintSha256); // Known before decryption.
        KeyAssert.Fails(SshKeyError.PassphraseRequired, () => parsed.Decrypt(null));
        KeyAssert.Fails(SshKeyError.PassphraseRequired, () => parsed.Decrypt(""));
        KeyAssert.Fails(SshKeyError.WrongPassphrase, () => parsed.Decrypt("not the passphrase"));
        using var key = parsed.Decrypt(Workspace.Passphrase);
        Assert.Equal(workspace.ReadText("id.pub").Trim(), key.AuthorizedKeysLine);
    }

    [KeygenTheory]
    [MemberData(nameof(Kinds))]
    public void Decrypts_every_key_type(string type, int bits, SshKeyAlgorithm algorithm)
    {
        using var workspace = new Workspace();
        using var key = KeyAssert.Open(workspace.NewKey(type, bits, Workspace.Passphrase), Workspace.Passphrase);
        Assert.Equal((algorithm, "unit test"), (key.Algorithm, key.Comment));
        Assert.Equal(workspace.Fingerprint("id"), key.FingerprintSha256);
    }

    [KeygenTheory]
    [InlineData(SshKeyGenerationType.Ed25519)]
    [InlineData(SshKeyGenerationType.EcdsaP521)]
    [InlineData(SshKeyGenerationType.Rsa2048)]
    public void Ssh_keygen_opens_and_re_encrypts_our_encrypted_export(SshKeyGenerationType type)
    {
        using var workspace = new Workspace();
        using var key = SshPrivateKey.Generate(type, "export");
        var text = key.ToOpenSshText("first pass");
        Assert.All(text.TrimEnd().Split('\n'), line => Assert.True(line.Length <= 70));
        Assert.Equal(Workspace.WithoutComment(key.AuthorizedKeysLine), workspace.PublicKeyOf(text, "first pass"));
        workspace.RunKeygen("-p", "-a", "2", "-P", "first pass", "-N", "second pass", "-f", "exported");
        using var changed = KeyAssert.Open(workspace.ReadText("exported"), "second pass");
        KeyAssert.Same(key, changed);
    }

    [Fact]
    public void A_public_key_that_does_not_match_is_refused()
    {
        using var key = SshPrivateKey.Generate(SshKeyGenerationType.Ed25519);
        using var other = SshPrivateKey.Generate(SshKeyGenerationType.Ed25519);
        var blob = PemBlock.ReadAll(key.ToOpenSshText())[0].Body;
        var at = blob.AsSpan().IndexOf(key.PublicKeyBlob.Span);
        other.PublicKeyBlob.Span.CopyTo(blob.AsSpan(at));
        KeyAssert.Fails(SshKeyError.InvalidKey, () => ParsedPrivateKey.Parse(blob));
    }

    [Fact]
    public void Key_types_we_do_not_support_are_named()
    {
        using var section = new SshWireWriter();
        section.UInt32(7);
        section.UInt32(7);
        section.String("sk-ssh-ed25519@openssh.com");
        section.Raw([1, 2]);
        using var outer = new SshWireWriter();
        outer.Raw(OpenSshKeyFormat.Magic);
        outer.String("none");
        outer.String("none");
        outer.String([]);
        outer.UInt32(1);
        outer.String([]);
        outer.String(section.Written);
        KeyAssert.Fails(SshKeyError.UnsupportedAlgorithm, "sk-ssh-ed25519@openssh.com", () => ParsedPrivateKey.Parse(outer.ToArray()));
    }
}
