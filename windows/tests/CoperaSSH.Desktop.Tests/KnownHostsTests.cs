using CoperaSSH.Keys;

namespace CoperaSSH.Desktop.Tests;

public sealed class KnownHostsTests
{
    private static readonly string Key = NewKey();

    private static string Sample =>
        $"""
        # a comment
        app.example.com,192.0.2.10 {Key} someone
        [db.example.com]:2222 {Key}
        |1|c2FsdA==|aGFzaA== {Key}
        *.example.net,!no.example.net {Key}
        @cert-authority *.example.org {Key}
        broken.example.com ssh-ed25519 AAAA
        app.example.com {Key}
        """;

    [Fact]
    public void Reads_what_can_be_imported_and_counts_the_rest()
    {
        var result = KnownHostsFile.Parse(Sample.ReplaceLineEndings("\r\n"));
        Assert.Equal(
            [("app.example.com", 22), ("192.0.2.10", 22), ("db.example.com", 2222)],
            result.Entries.Select(entry => (entry.Host, entry.Port)));
        Assert.Equal((1, 1, 2, 1), (result.Hashed, result.Markers, result.Patterns, result.Invalid));
    }

    [Fact]
    public void Imports_only_after_the_list_was_confirmed()
    {
        using var folder = new TemporaryFolder();
        Bench.Run(
            async bench =>
            {
                bench.Dialogs.Answer = DialogChoice.Cancel;
                await bench.Main.ImportKnownHostsAsync();
                Assert.Empty(bench.Snapshot.KnownHosts);
                var question = Assert.Single(bench.Dialogs.Asked);
                Assert.Equal("Import 3 hosts", question.Action);
                Assert.Contains("• [db.example.com]:2222  ED25519  SHA256:", question.Message, StringComparison.Ordinal);
                Assert.Contains("Skipped: 1 hashed host, 1 @cert-authority or @revoked line, 2 wildcard patterns", question.Message, StringComparison.Ordinal);

                bench.Dialogs.Answer = DialogChoice.Primary;
                await bench.Main.ImportKnownHostsAsync();
                Assert.Equal(3, bench.Snapshot.KnownHosts.Count());
                await bench.Main.ImportKnownHostsAsync();
                Assert.StartsWith("Nothing new to import", bench.Dialogs.Asked[^1].Message, StringComparison.Ordinal);
                Assert.False(bench.Dialogs.Asked[^1].HasCancel);
            },
            knownHosts: folder.File("known_hosts", Sample));
    }

    [Fact]
    public void A_missing_file_is_a_notice() => Bench.Run(async bench =>
    {
        await bench.Main.ImportKnownHostsAsync();
        Assert.StartsWith("There is no", Assert.Single(bench.Dialogs.Asked).Message, StringComparison.Ordinal);
    });

    private static string NewKey()
    {
        using var key = SshPrivateKey.Generate(SshKeyGenerationType.Ed25519);
        return key.AuthorizedKeysLine;
    }
}
