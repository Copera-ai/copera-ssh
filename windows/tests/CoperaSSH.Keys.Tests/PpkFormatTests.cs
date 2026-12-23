namespace CoperaSSH.Keys.Tests;

public class PpkFormatTests
{
    // TEST-ONLY KEY, used nowhere else: the Ed25519 seed 00…1F, with the comment and the passphrase "termio-fixture". The same
    // files are in the tests of the macOS app, whose Argon2 is another implementation.
    private const string FixturePassphrase = "termio-fixture";
    private const string FixtureFingerprint = "SHA256:lbmsoA0yIEcEiVDRnMWuzm+nV+3ZEEpVIURqFoeSspg";

    private const string FixtureV2 = """
        PuTTY-User-Key-File-2: ssh-ed25519
        Encryption: aes256-cbc
        Comment: termio-fixture
        Public-Lines: 2
        AAAAC3NzaC1lZDI1NTE5AAAAIAOhB7/zzhC+HXDdGOdLwJln5NYwm6UNXx3chmQS
        VTG4
        Private-Lines: 1
        heF7Jy+lAyIf2/AfGKCNcaLLdhT6RGDwJbL7pvTMjWdPTMscUhc+apgUcJzsflu3
        Private-MAC: 91575a8820f2443ed146ec8c3786e15ddd792603

        """;

    private const string FixtureV3 = """
        PuTTY-User-Key-File-3: ssh-ed25519
        Encryption: aes256-cbc
        Comment: termio-fixture
        Public-Lines: 2
        AAAAC3NzaC1lZDI1NTE5AAAAIAOhB7/zzhC+HXDdGOdLwJln5NYwm6UNXx3chmQS
        VTG4
        Key-Derivation: Argon2id
        Argon2-Memory: 64
        Argon2-Passes: 2
        Argon2-Parallelism: 1
        Argon2-Salt: 000102030405060708090a0b0c0d0e0f
        Private-Lines: 1
        +/jplYl3LQMhC3zVNggs/+xa1h9lEzS0baUgwvOLEFFb1rx1JpCzELiOFHJHyj8z
        Private-MAC: 7bf63e1d04694a4acb6020b68c7e37e8be3c7a1fff45c949b617d4e91eb52443

        """;

    public static TheoryData<SshKeyGenerationType, int, string> Cases
    {
        get
        {
            var data = new TheoryData<SshKeyGenerationType, int, string>();
            foreach (var type in Enum.GetValues<SshKeyGenerationType>().Where(type => type != SshKeyGenerationType.Rsa4096))
            {
                foreach (var version in new[] { 2, 3 })
                {
                    data.Add(type, version, "");
                    data.Add(type, version, Workspace.Passphrase);
                }
            }

            return data;
        }
    }

    [Theory]
    [MemberData(nameof(Cases))]
    public void Reads_both_versions(SshKeyGenerationType type, int version, string passphrase)
    {
        using var key = SshPrivateKey.Generate(type, "putty test");
        using var parsed = ParsedPrivateKey.Parse(new PpkBuilder(version, passphrase).Build(key));
        Assert.Equal(version == 2 ? PrivateKeyFormat.Ppk2 : PrivateKeyFormat.Ppk3, parsed.Format);
        Assert.Equal((passphrase.Length > 0, "putty test"), (parsed.IsEncrypted, parsed.Comment));
        Assert.Equal((key.Algorithm, key.FingerprintSha256), (parsed.Algorithm, parsed.FingerprintSha256));
        if (parsed.IsEncrypted)
        {
            KeyAssert.Fails(SshKeyError.PassphraseRequired, () => parsed.Decrypt(null));
            KeyAssert.Fails(SshKeyError.WrongPassphrase, () => parsed.Decrypt("wrong passphrase"));
        }

        using var opened = parsed.Decrypt(passphrase);
        KeyAssert.Same(key, opened);
    }

    [Theory]
    [InlineData("Argon2d")]
    [InlineData("Argon2i")]
    [InlineData("Argon2id")]
    public void Every_argon2_flavour(string flavour)
    {
        using var key = SshPrivateKey.Generate(SshKeyGenerationType.Ed25519);
        using var opened = KeyAssert.Open(new PpkBuilder(3, "p") { Flavour = flavour, Lanes = 2 }.Build(key), "p");
        KeyAssert.Same(key, opened);
    }

    [Theory]
    [InlineData(FixtureV2, 2)]
    [InlineData(FixtureV3, 3)]
    public void The_fixtures_of_the_macos_app_decrypt(string fixture, int version)
    {
        using var parsed = ParsedPrivateKey.Parse(fixture);
        KeyAssert.Fails(SshKeyError.WrongPassphrase, () => parsed.Decrypt("termio-fixturf"));
        using var key = parsed.Decrypt(FixturePassphrase);
        Assert.Equal((FixtureFingerprint, "termio-fixture"), (key.FingerprintSha256, key.Comment));
        Assert.Equal(fixture.ReplaceLineEndings("\n"), new PpkBuilder(version, FixturePassphrase) { Padding = 0xA0 }.Build(key));
    }

    [Theory]
    [InlineData(2)]
    [InlineData(3)]
    public void A_changed_file_fails_its_integrity_check(int version)
    {
        using var key = SshPrivateKey.Generate(SshKeyGenerationType.EcdsaP256, "original");
        string Tampered(string passphrase) => new PpkBuilder(version, passphrase).Build(key)
            .Replace("Comment: original", "Comment: changed", StringComparison.Ordinal);
        KeyAssert.Fails(SshKeyError.IntegrityCheckFailed, () => ParsedPrivateKey.Parse(Tampered("")));
        KeyAssert.Fails(SshKeyError.WrongPassphrase, () => KeyAssert.Open(Tampered("p"), "p"));
    }

    [Theory]
    [InlineData("Argon2-Memory: 64", "Argon2-Memory: 99999999")]
    [InlineData("Argon2-Memory: 64", "Argon2-Memory: 7")]
    [InlineData("Argon2-Passes: 2", "Argon2-Passes: 0")]
    [InlineData("Argon2-Passes: 2", "Argon2-Passes: 100000")]
    [InlineData("Argon2-Memory: 64\nArgon2-Passes: 2", "Argon2-Memory: 1048576\nArgon2-Passes: 5")]
    [InlineData("Argon2-Parallelism: 1", "Argon2-Parallelism: 0")]
    [InlineData("Argon2-Salt: 0001020304050607", "Argon2-Salt: ")]
    [InlineData("Argon2id", "Argon3")]
    public void Hostile_argon2_parameters_are_refused(string original, string changed)
    {
        var text = FixtureV3.ReplaceLineEndings("\n").Replace(original, changed, StringComparison.Ordinal);
        if (changed.EndsWith(": ", StringComparison.Ordinal))
        {
            text = text.Replace("08090a0b0c0d0e0f", "", StringComparison.Ordinal);
        }

        KeyAssert.Fails(SshKeyError.UnsupportedPuttyEncryption, () => KeyAssert.Open(text, FixturePassphrase));
    }

    [Theory]
    [InlineData("PuTTY-User-Key-File-1: ssh-rsa\nEncryption: none\n", SshKeyError.InvalidFormat)]
    [InlineData("PuTTY-User-Key-File-2: ssh-dss\nEncryption: none\n", SshKeyError.UnsupportedAlgorithm)]
    [InlineData("PuTTY-User-Key-File-2: ssh-rsa\nEncryption: rot13\n", SshKeyError.UnsupportedCipher)]
    [InlineData("PuTTY-User-Key-File-2: ssh-rsa\nEncryption: none\nComment: c\nPublic-Lines: 9999\n", SshKeyError.InvalidFormat)]
    [InlineData("PuTTY-User-Key-File-", SshKeyError.InvalidFormat)]
    public void Other_files_are_typed_errors(string text, SshKeyError error) => KeyAssert.Fails(error, () => ParsedPrivateKey.Parse(text));
}
