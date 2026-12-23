using CoperaSSH.Core;
using CoperaSSH.Keys;

namespace CoperaSSH.Desktop.Tests;

public sealed class KeyTests
{
    private static string NewKeyText(string? passphrase = null, string comment = "demo@example.com")
    {
        using var key = SshPrivateKey.Generate(SshKeyGenerationType.Ed25519, comment);
        return key.ToOpenSshText(passphrase);
    }

    [Fact]
    public void Pasting_a_key_recognises_it_and_saves_it() => Bench.Run(async bench =>
    {
        bench.Main.StartNewKey();
        var form = (NewKeyModel)bench.Main.Panel!;
        Assert.False(form.CanSave);
        form.PastedKey = "ssh-ed25519 AAAA not a private key";
        Assert.StartsWith("This is a public key", form.Error, StringComparison.Ordinal);

        form.PastedKey = NewKeyText();
        Assert.Equal(("", "OpenSSH ED25519 key", "demo@example.com"), (form.Error, form.Summary, form.Label));
        Assert.StartsWith("SHA256:", form.Fingerprint, StringComparison.Ordinal);
        await form.SaveAsync();
        var details = Assert.IsType<KeyDetailsModel>(bench.Main.Panel);
        Assert.Equal(form.Fingerprint, details.Fingerprint);
        Assert.Equal("This key has no passphrase.", details.PassphraseStatus);
    });

    [Fact]
    public void An_encrypted_file_needs_its_passphrase_which_is_saved_only_on_request() => Bench.Run(async bench =>
    {
        using var folder = new TemporaryFolder();
        bench.Shell.Path = folder.File("deploy.pem", NewKeyText("open sesame"));
        bench.Main.StartNewKey(NewKeyMode.Import);
        var form = (NewKeyModel)bench.Main.Panel!;
        await form.ChooseFileAsync();
        Assert.Equal(("deploy.pem", "deploy", true, false), (form.FileName, form.Label, form.NeedsPassphrase, form.CanSave));

        form.Passphrase = "wrong";
        await form.SaveAsync();
        Assert.Equal("Wrong passphrase. Try again.", form.Error);
        Assert.Empty(bench.Snapshot.Keys);

        form.Passphrase = "open sesame";
        await form.SaveAsync();
        var key = Assert.Single(bench.Snapshot.Keys);
        Assert.Null(key.Passphrase);
        Assert.True(KeyImport.IsEncrypted(key));
    });

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void An_import_that_is_cancelled_or_closed_saves_nothing(bool isClosed) => Bench.Run(async bench =>
    {
        bench.Main.StartNewKey();
        var form = (NewKeyModel)bench.Main.Panel!;
        form.PastedKey = NewKeyText("open sesame");
        form.Passphrase = "open sesame";
        var saving = form.SaveAsync();
        Assert.True(form.IsWorking);
        if (isClosed)
        {
            bench.Main.ClosePanel();
        }
        else
        {
            form.CancelSaving();
        }

        await saving;
        Assert.False(form.IsWorking);
        Assert.Empty(bench.Snapshot.Keys);
        if (!isClosed)
        {
            Assert.Equal(("", "open sesame"), (form.Error, form.Passphrase));
            await form.SaveAsync();
            Assert.Single(bench.Snapshot.Keys);
        }
    });

    [Fact]
    public void A_cancelled_change_of_the_passphrase_leaves_the_key_as_it_was() => Bench.Run(async bench =>
    {
        var key = await bench.AddAsync(KeyImport.ToItem(KeyImport.Generate(SshKeyGenerationType.Ed25519, "", null), "deploy", bench.Vault, null));
        bench.Main.OpenDetails(key.Id);
        var details = (KeyDetailsModel)bench.Main.Panel!;
        details.Begin(PassphraseEdit.Change);
        details.NewPassphrase = details.RepeatedPassphrase = "first";
        var applying = details.ApplyAsync();
        details.Cancel();
        await applying;
        Assert.Equal((false, PassphraseEdit.None), (details.IsWorking, details.Edit));
        Assert.False(KeyImport.IsEncrypted(bench.Snapshot.Keys.Single()));
    });

    [Fact]
    public void A_file_that_cannot_be_a_key_says_so() => Bench.Run(async bench =>
    {
        using var folder = new TemporaryFolder();
        bench.Main.StartNewKey();
        var form = (NewKeyModel)bench.Main.Panel!;
        await form.LoadFileAsync(folder.File("big.pem", new string('x', KeyImport.MaxFileSize + 1)));
        Assert.Equal("The file is too large to be a key.", form.Error);
        await form.LoadFileAsync(Path.Combine(folder.Path, "missing"));
        Assert.Equal("The file could not be read.", form.Error);
    });

    [Fact]
    public void A_key_generated_from_a_host_returns_to_it_and_is_used() => Bench.Run(async bench =>
    {
        var host = await bench.AddAsync(new Host { VaultId = bench.Vault, Address = "app.example.com" });
        bench.Main.OpenDetails(host.Id);
        var details = (HostDetailsModel)bench.Main.Panel!;
        bench.Main.StartNewKeyFor(details);
        Assert.True(bench.Main.CanGoBackInPanel);
        var form = (NewKeyModel)bench.Main.Panel!;
        form.Mode = NewKeyMode.Generate;
        form.Passphrase = "open sesame";
        form.SavesPassphrase = true;
        await form.SaveAsync();

        Assert.Same(details, bench.Main.Panel);
        var key = Assert.Single(bench.Snapshot.Keys);
        Assert.Equal((key.Id, "ED25519 key", "open sesame"), (details.KeyId!.Value, key.Label, key.Passphrase));
        Assert.Equal(key.Id, bench.HostNamed("app.example.com").KeyId);
    });

    [Fact]
    public void The_passphrase_of_a_stored_key_can_be_added_saved_forgotten_and_removed() => Bench.Run(async bench =>
    {
        var key = await bench.AddAsync(KeyImport.ToItem(KeyImport.Generate(SshKeyGenerationType.Ed25519, "", null), "deploy", bench.Vault, null));
        bench.Main.OpenDetails(key.Id);
        var details = (KeyDetailsModel)bench.Main.Panel!;
        KeyItem Stored() => bench.Snapshot.Keys.Single();

        details.Begin(PassphraseEdit.Change);
        Assert.False(details.AsksCurrent);
        details.NewPassphrase = "first";
        details.RepeatedPassphrase = "other";
        Assert.False(details.CanApply);
        details.RepeatedPassphrase = "first";
        await details.ApplyAsync();
        Assert.True(KeyImport.IsEncrypted(Stored()));
        Assert.Null(Stored().Passphrase);

        details.IsPassphraseSaved = true;
        details.CurrentPassphrase = "wrong";
        await details.ApplyAsync();
        Assert.Equal("Wrong passphrase. Try again.", details.Error);
        details.CurrentPassphrase = "first";
        await details.ApplyAsync();
        Assert.Equal("first", Stored().Passphrase);
        Assert.Equal(PassphraseEdit.None, details.Edit);

        details.IsPassphraseSaved = false;
        await bench.Main.SaveAsync();
        Assert.Null(Stored().Passphrase);

        details.Begin(PassphraseEdit.Remove);
        details.CurrentPassphrase = "first";
        await details.ApplyAsync();
        Assert.False(KeyImport.IsEncrypted(Stored()));
        Assert.Equal(key.PublicKey, Stored().PublicKey);
    });

    [Theory]
    [InlineData("id_ed25519", "id_ed25519")]
    [InlineData("deploy.PEM", "deploy")]
    [InlineData("my.server.key", "my.server")]
    public void A_label_comes_from_the_file_name(string fileName, string label) => Assert.Equal(label, KeyImport.LabelFor(fileName));

    [Theory]
    [InlineData("deploy key/1", "deploy_key_1.pub")]
    [InlineData("..", "key.pub")]
    public void An_exported_file_name_is_safe(string label, string fileName) => Assert.Equal(fileName, KeyImport.PublicKeyFileName(label));
}
